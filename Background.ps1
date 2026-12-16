# Sends inside an added account's ChatGPT window without showing it or touching the keyboard, mouse,
# clipboard or focus. It talks to the page over Chromium's DevTools connection, which Open-ChatGPT
# turns on for the extra copies. The port is random and only reachable from this PC.

function Get-DevToolsPage([string]$dir) {
    # The app writes its port here at startup. Null if it isn't running or isn't ready yet.
    $file = Join-Path $dir 'DevToolsActivePort'
    if (-not (Test-Path $file)) { return $null }
    try {
        $port = @(Get-Content $file)[0]
        $pages = Invoke-RestMethod "http://127.0.0.1:$port/json/list" -TimeoutSec 5
        return $pages | Where-Object { $_.type -eq 'page' -and $_.url -like 'app://-/index.html*' } | Select-Object -First 1
    } catch { return $null }
}

function Connect-Page($page) {
    $socket = New-Object System.Net.WebSockets.ClientWebSocket
    if (-not $socket.ConnectAsync([Uri]$page.webSocketDebuggerUrl, [Threading.CancellationToken]::None).Wait(5000)) {
        $socket.Dispose(); throw 'Could not connect to the ChatGPT window.'
    }
    return [pscustomobject]@{ socket = $socket; id = 0 }
}

function Invoke-Page($conn, [string]$method, $params = @{}) {
    $conn.id++
    $none = [Threading.CancellationToken]::None
    $json = @{ id = $conn.id; method = $method; params = $params } | ConvertTo-Json -Depth 6 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    [void]$conn.socket.SendAsync((New-Object 'ArraySegment[byte]' (, $bytes)), 'Text', $true, $none).Wait(5000)
    $buffer = New-Object byte[] 65536
    while ($true) {
        $stream = New-Object IO.MemoryStream
        do {
            $read = $conn.socket.ReceiveAsync((New-Object 'ArraySegment[byte]' (, $buffer)), $none)
            if (-not $read.Wait(10000)) { throw 'ChatGPT did not answer in time.' }
            if ($read.Result.MessageType -eq 'Close') { throw 'The ChatGPT window closed.' }
            $stream.Write($buffer, 0, $read.Result.Count)
        } until ($read.Result.EndOfMessage)
        $reply = [Text.Encoding]::UTF8.GetString($stream.ToArray()) | ConvertFrom-Json
        if ($reply.id -ne $conn.id) { continue }   # an event, or a late answer to something else
        if ($reply.error) { throw "ChatGPT window: $($reply.error.message)" }
        return $reply.result
    }
}

function Test-Page($conn, [string]$script) {
    $r = Invoke-Page $conn 'Runtime.evaluate' @{ expression = "(() => { $script })()"; returnByValue = $true }
    if ($r.exceptionDetails) { throw "ChatGPT window: $($r.exceptionDetails.exception.description)" }
    return $r.result.value
}

function Wait-Page($conn, [string]$script, [int]$seconds) {
    $until = (Get-Date).AddSeconds($seconds)
    do {
        if (Test-Page $conn $script) { return $true }
        Wait-Ui 250
    } while ((Get-Date) -lt $until)
    return $false
}

function Hide-ChatGPT($acc) {
    for ($i = 0; $i -lt 20; $i++) {
        $p = Get-ChatGPTProcess $acc
        if ($p -and $p.MainWindowHandle -ne [IntPtr]::Zero) { [void][AP]::ShowWindow($p.MainWindowHandle, 7); return }   # minimize without taking focus
        Wait-Ui 250
    }
}

$script:PageHelpers = @'
const box = [...document.querySelectorAll('.ProseMirror[contenteditable="true"]')].find(e => e.getClientRects().length);
const send = () => [...document.querySelectorAll('button')].find(b => /^send( message)?$/i.test(b.getAttribute('aria-label') || '') && b.getClientRects().length);
const plain = s => s.replace(/[^\p{L}\p{N}]/gu, '');
'@

function Send-InBackground($acc, [string]$message, [switch]$Rehearse) {
    if ([string]::IsNullOrWhiteSpace($message)) { throw 'The message is empty.' }
    $dir = Get-ProfileDir $acc
    $opened = -not (Get-ChatGPTProcess $acc)
    if ($opened) { Open-ChatGPT $acc }
    $page = Get-DevToolsPage $dir
    for ($i = 0; $i -lt 40 -and -not $page; $i++) { Wait-Ui 1000; $page = Get-DevToolsPage $dir }
    if (-not $page) { throw "$($acc.name)'s ChatGPT is not responding. Close its window completely and try again." }
    if ($opened) { Hide-ChatGPT $acc }

    $conn = Connect-Page $page
    try {
        # Act as if focused, so the page behaves the same while hidden behind other windows.
        [void](Invoke-Page $conn 'Emulation.setFocusEmulationEnabled' @{ enabled = $true })

        # 1. Open the chat from the sidebar.
        $chat = ConvertTo-Json $acc.target.Trim()
        $find = "const item = [...document.querySelectorAll('[role=`"listitem`"], li')].find(e => e.innerText.trim() === $chat); const b = item && (item.querySelector('button, a') || item);"
        if (-not (Wait-Page $conn "$find return !!b;" 25)) {
            throw "Couldn't find '$($acc.target)' in $($acc.name)'s ChatGPT. Press Open ChatGPT and check it is signed in and past the welcome screens."
        }
        [void](Test-Page $conn "$find b.click(); return true;")
        if (-not (Wait-Page $conn "return document.title.trim() === $chat;" 10)) { throw "Couldn't open '$($acc.target)'; nothing was sent." }
        Wait-Ui 800

        # 2. Type the message, replacing anything in the box.
        if (-not (Wait-Page $conn "$script:PageHelpers return !!box;" 10)) { throw "Couldn't find the message box in ChatGPT." }
        $want = ConvertTo-Json $message
        $hasText = "$script:PageHelpers return !!box && plain(box.innerText) === plain($want);"
        $typed = $false
        for ($i = 0; $i -lt 3 -and -not $typed; $i++) {
            [void](Test-Page $conn "$script:PageHelpers box.focus(); document.getSelection().selectAllChildren(box); return true;")
            Wait-Ui 100
            [void](Invoke-Page $conn 'Input.insertText' @{ text = $message })
            $typed = Wait-Page $conn $hasText 3
        }
        if (-not $typed) { throw 'The message did not appear in the box; nothing was sent.' }
        if (-not (Wait-Page $conn "$script:PageHelpers const b = send(); return !!b && !b.disabled;" 5)) { throw "ChatGPT's Send button is not available; nothing was sent." }

        # 3. Send, and make sure it left the box.
        if ($Rehearse) {
            [void](Test-Page $conn "$script:PageHelpers box.focus(); document.getSelection().selectAllChildren(box); document.execCommand('delete'); return true;")
        } else {
            [void](Test-Page $conn "$script:PageHelpers send().click(); return true;")
        }
        if (-not (Wait-Page $conn "$script:PageHelpers return !!box && !plain(box.innerText).includes(plain($want));" 10)) { throw 'ChatGPT did not accept the message; it is still in the box.' }
    } finally {
        try { [void](Invoke-Page $conn 'Emulation.setFocusEmulationEnabled' @{ enabled = $false }) } catch { }
        $conn.socket.Dispose()
        if ($opened) { Hide-ChatGPT $acc }   # ChatGPT brings itself back up while starting
    }
}
