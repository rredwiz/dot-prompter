# Dot Prompter
# Repeatedly sends a message to a chat (e.g. "Dot") in the ChatGPT desktop app, for one or more accounts.
# Each extra account gets its own copy of the app with its own saved sign-in, so all stay signed in at once.
# Windows PowerShell 5.1, no extra installs. Launch with Start-AutoPrompter.vbs (no console window).
#
#   -SendOnce "text"   send a single message and exit (for testing)
#   -Account "name"    which account -SendOnce uses (default: the first one)
#   -AutoStart         resume the accounts that were running (used by the Windows startup shortcut)

param(
    [string]$SendOnce,
    [string]$Account,
    [switch]$AutoStart
)

$ErrorActionPreference = 'Stop'
$AppDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $AppDir 'config.json'
$LogPath    = Join-Path $AppDir 'prompter.log'
$AppName    = 'Dot Prompter'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes, WindowsBase
. (Join-Path $AppDir 'Variations.ps1')
. (Join-Path $AppDir 'Background.ps1')

Add-Type @"
using System;
using System.IO;
using System.Runtime.InteropServices;
public static class AP {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, uint d, UIntPtr e);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint flags);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }

    public static bool Focus(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, 9);            // SW_RESTORE
        // Extra copies sometimes open far off screen, next to where a minimized window is parked.
        if (MonitorFromWindow(h, 0) == IntPtr.Zero) SetWindowPos(h, IntPtr.Zero, 80, 80, 1100, 760, 0x0014);   // NOZORDER | NOACTIVATE
        IntPtr fg = GetForegroundWindow();
        uint fgThread = GetWindowThreadProcessId(fg, IntPtr.Zero);
        uint me = GetCurrentThreadId();
        bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        if (attached) AttachThreadInput(me, fgThread, false);
        return GetForegroundWindow() == h;
    }

    // Handles read-only files and very long paths, and removes links without following them.
    public static void DeleteTree(string dir) {
        foreach (string f in Directory.GetFiles(dir)) { File.SetAttributes(f, FileAttributes.Normal); File.Delete(f); }
        foreach (string d in Directory.GetDirectories(dir)) {
            if ((File.GetAttributes(d) & FileAttributes.ReparsePoint) != 0) Directory.Delete(d); else DeleteTree(d);
        }
        File.SetAttributes(dir, FileAttributes.Normal);
        Directory.Delete(dir);
    }

    // Only clicks if that spot really belongs to the given window, never on whatever else is there.
    public static void Click(IntPtr h, int x, int y) {
        POINT at; at.X = x; at.Y = y;
        if (GetAncestor(WindowFromPoint(at), 2) != h) return;
        POINT old; GetCursorPos(out old);
        SetCursorPos(x, y);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);   // left down
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);   // left up
        SetCursorPos(old.X, old.Y);
    }
}
"@

# UI Automation reports physical pixels; match that for clicks.
[void][AP]::SetProcessDPIAware()

# ---------------------------------------------------------------- config + log

# An account with an empty profile is the normal ChatGPT app. Any other profile is a folder name
# under accountsFolder holding that account's own app data and sign-in.
$AccountDefaults = [ordered]@{
    name       = 'My account'
    profile    = ''
    message    = 'Keep all six sub-agents running on 6.3 Astra persistent mode. Do not reply to this message, stay completely silent. Great work!'   # what the Default button restores
    autoVary   = $true
    target     = 'Dot'
    minMinutes = 25
    maxMinutes = 35
    running    = $false
}

function Limit-Minutes($n) { return [int][math]::Max(1, [math]::Min(1440, [int]$n)) }

function New-Account($values) {
    $acc = [ordered]@{}
    foreach ($k in $AccountDefaults.Keys) {
        $acc[$k] = $AccountDefaults[$k]
        if ($null -ne $values.$k) { $acc[$k] = $values.$k }
    }
    $acc.minMinutes = Limit-Minutes $acc.minMinutes
    $acc.maxMinutes = [math]::Max($acc.minMinutes, (Limit-Minutes $acc.maxMinutes))
    # Not saved:
    $acc.active   = $false
    $acc.nextSend = [datetime]::MaxValue
    $acc.note     = ''
    $acc.recent   = New-Object 'System.Collections.Generic.List[string]'
    $acc.history  = New-Object 'System.Collections.Generic.List[object]'
    return [pscustomobject]$acc
}

function Load-Config {
    $cfg = [pscustomobject]@{
        # Not under AppData: Windows redirects the ChatGPT app's files there, so Remove would miss them.
        accountsFolder   = Join-Path $env:USERPROFILE 'DotPrompter\accounts'
        startWithWindows = $false
        accounts         = New-Object System.Collections.ArrayList
    }
    $saved = $null
    if (Test-Path $ConfigPath) {
        try { $saved = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch {
            # Keep the unreadable file: it is the only record of which folder belongs to whom.
            Copy-Item $ConfigPath "$ConfigPath.broken" -Force
        }
    }
    if ($saved) {
        if ($saved.accountsFolder) { $cfg.accountsFolder = $saved.accountsFolder }
        $cfg.startWithWindows = [bool]$saved.startWithWindows
        if ($saved.accounts) {
            foreach ($a in $saved.accounts) { [void]$cfg.accounts.Add((New-Account $a)) }
        } elseif ($saved.message) {
            # Settings from before there were multiple accounts: the old interval becomes the shortest wait.
            [void]$cfg.accounts.Add((New-Account @{
                message = $saved.message; target = $saved.target
                minMinutes = $saved.intervalMinutes; maxMinutes = [int]$saved.intervalMinutes + 5
                running = [bool]$saved.autoRunOnOpen
            }))
        }
    }
    if ($cfg.accounts.Count -eq 0) { [void]$cfg.accounts.Add((New-Account @{})) }
    return $cfg
}

function Save-Config($cfg) {
    $out = [ordered]@{
        accountsFolder   = $cfg.accountsFolder
        startWithWindows = $cfg.startWithWindows
        accounts         = @($cfg.accounts | Select-Object @($AccountDefaults.Keys))
    }
    ($out | ConvertTo-Json -Depth 4) | Set-Content -Path $ConfigPath -Encoding UTF8
}

function Write-Log([string]$text) {
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
    try { Add-Content -Path $LogPath -Value $line -Encoding UTF8 } catch { }
}

# ---------------------------------------------------------------- automation

$UIA = [System.Windows.Automation.AutomationElement]
$CT  = [System.Windows.Automation.ControlType]
$Scope = [System.Windows.Automation.TreeScope]

function New-Cond($prop, $value) { New-Object System.Windows.Automation.PropertyCondition($prop, $value) }
function And-Cond($a, $b) { New-Object System.Windows.Automation.AndCondition($a, $b) }

function Find-Element($root, $cond, [int]$tries = 6) {
    # Electron builds its accessibility tree lazily: the first query can come back empty.
    for ($i = 0; $i -lt $tries; $i++) {
        $el = $root.FindFirst($Scope::Descendants, $cond)
        if ($el) { return $el }
        Start-Sleep -Milliseconds 700
    }
    return $null
}

function Find-MessageBox($root, [int]$tries = 10) {
    # The class is 'ProseMirror', or 'ProseMirror ProseMirror-focused' while the box has the cursor.
    for ($i = 0; $i -lt $tries; $i++) {
        foreach ($el in $root.FindAll($Scope::Descendants, (New-Cond $UIA::ControlTypeProperty $CT::Edit))) {
            if ($el.Current.ClassName -match '\bProseMirror\b') { return $el }
        }
        Start-Sleep -Milliseconds 700
    }
    return $null
}

function Wait-BoxText($root, [string]$message, [bool]$present) {
    # Waits up to 3 seconds for the message to show up in (or leave) the box. Letters and digits only,
    # since ChatGPT may restyle quotes, lists and line breaks.
    $want = $message -replace '[^\p{L}\p{N}]', ''
    for ($i = 0; $i -lt 12; $i++) {
        $box = Find-MessageBox $root 1
        if ($box) {
            $text = $box.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern).DocumentRange.GetText(-1)
            $has = ($text -replace '[^\p{L}\p{N}]', '').Contains($want)
            if ($has -eq $present) { return $true }
        }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Wait-Ui([int]$ms) {
    $until = (Get-Date).AddMilliseconds($ms)
    while ((Get-Date) -lt $until) {
        [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([action]{}, 'Background')   # keeps the window alive
        Start-Sleep -Milliseconds 50
    }
}

function Get-ProfileDir($acc) {
    if (-not $acc.profile) { return '' }
    return Join-Path $cfg.accountsFolder $acc.profile
}

function Get-ChatGPTProcess($acc) {
    # Match on the data folder in the command line so a message can never go to someone else's window.
    $dir = Get-ProfileDir $acc
    foreach ($p in Get-CimInstance Win32_Process -Filter "Name='ChatGPT.exe' OR Name='chatgpt-desktop.exe'") {
        if (-not $p.CommandLine -or $p.CommandLine -match '\s--type=') { continue }
        $m = [regex]::Match($p.CommandLine, '--user-data-dir="?([^"]+)')
        if ($m.Groups[1].Value.Trim() -eq $dir) {
            $proc = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
            if ($proc) { return $proc }
        }
    }
    return $null
}

function Open-ChatGPT($acc) {
    # The main app has to open the way the Start menu does it; the alias below would make a second copy of it.
    $dir = Get-ProfileDir $acc
    if (-not $dir) { Start-Process 'shell:AppsFolder\OpenAI.Codex_2p2nqsd0c76g0!App'; return }

    # Extra copies go through the app's registered alias: starting ChatGPT.exe directly makes them freeze.
    $alias = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\chatgpt-desktop.exe'
    if (-not (Test-Path $alias)) { throw 'The ChatGPT desktop app is not installed (get it from the Microsoft Store).' }
    $codexHome = Join-Path $dir 'codex-home'
    New-Item -ItemType Directory -Force -Path $codexHome | Out-Null
    $oldHome = $env:CODEX_HOME
    try {
        $env:CODEX_ELECTRON_USER_DATA_PATH = $dir
        $env:CODEX_HOME = $codexHome
        # Without the last three flags, ChatGPT stops loading whenever another window covers it.
        Start-Process -FilePath $alias -ArgumentList ("--user-data-dir=`"$dir`" --remote-debugging-port=0" +   # used by Background.ps1
            ' --disable-features=CalculateNativeWinOcclusion --disable-backgrounding-occluded-windows --disable-renderer-backgrounding')
    } finally {
        $env:CODEX_ELECTRON_USER_DATA_PATH = $null
        $env:CODEX_HOME = $oldHome
    }
}

function Send-Message($acc, [string]$message) {
    # Added accounts send invisibly. The normal ChatGPT app can't be given the launch flag that needs, so it is brought to the front.
    if ($acc.profile) { Send-InBackground $acc $message } else { Send-Prompt $acc $message }
}

function Show-ChatGPT($acc) {
    $p = Get-ChatGPTProcess $acc
    if ($p -and $p.MainWindowHandle -ne [IntPtr]::Zero) { [void][AP]::Focus($p.MainWindowHandle) } else { Open-ChatGPT $acc }
}

function Get-ChatGPTWindow($acc) {
    $p = Get-ChatGPTProcess $acc
    if ($p -and $p.MainWindowHandle -ne [IntPtr]::Zero) {
        if (-not $p.Responding) { throw "$($acc.name)'s ChatGPT is not responding." }
        return $p.MainWindowHandle
    }
    # Closed, or hidden in the tray: opening it again brings the window back.
    Open-ChatGPT $acc
    for ($i = 0; $i -lt 45; $i++) {
        Wait-Ui 1000
        $p = Get-ChatGPTProcess $acc
        if ($p -and $p.MainWindowHandle -ne [IntPtr]::Zero -and $p.Responding) {
            Wait-Ui 8000   # let it finish loading the sidebar
            return $p.MainWindowHandle
        }
    }
    throw "$($acc.name)'s ChatGPT did not open."
}

function Get-ClipboardTextSafe {
    try { if ([System.Windows.Forms.Clipboard]::ContainsText()) { return [System.Windows.Forms.Clipboard]::GetText() } } catch { }
    return $null
}

function Send-Prompt($acc, [string]$message) {
    $target = $acc.target.Trim()
    if ([string]::IsNullOrWhiteSpace($message)) { throw 'The message is empty.' }

    $prevFg       = [AP]::GetForegroundWindow()
    $hwnd         = Get-ChatGPTWindow $acc
    $wasMinimized = [AP]::IsIconic($hwnd)
    $clipBackup   = Get-ClipboardTextSafe

    try {
        [void][AP]::Focus($hwnd)
        Start-Sleep -Milliseconds 400
        $root = $UIA::FromHandle($hwnd)

        # 1. Open the target chat from the sidebar (e.g. "Dot").
        if (-not [string]::IsNullOrWhiteSpace($target)) {
            $item = Find-Element $root (And-Cond (New-Cond $UIA::ControlTypeProperty $CT::ListItem) (New-Cond $UIA::NameProperty $target))
            if (-not $item) { throw "Couldn't find '$target' in $($acc.name)'s ChatGPT sidebar. Open that window and check it is signed in and past the welcome screens." }
            $btn = $item.FindFirst($Scope::Descendants, (New-Cond $UIA::ControlTypeProperty $CT::Button))
            if (-not $btn) { $btn = $item }
            $inv = $null
            if ($btn.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$inv)) { $inv.Invoke() }
            else { $r = $btn.Current.BoundingRectangle; [AP]::Click($hwnd, [int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) }
            Start-Sleep -Milliseconds 1200
        }

        # 2. Find the message box and give it keyboard focus.
        $edit = Find-MessageBox $root
        if (-not $edit) { throw "Couldn't find the message box in ChatGPT." }

        [void][AP]::Focus($hwnd)
        try { $edit.SetFocus() } catch { }
        Start-Sleep -Milliseconds 250
        if ([AP]::GetForegroundWindow() -ne $hwnd -or -not $UIA::FocusedElement.Current.ClassName.Contains('ProseMirror')) {
            $r = $edit.Current.BoundingRectangle
            [AP]::Click($hwnd, [int]($r.X + 40), [int]($r.Y + $r.Height / 2))
            Start-Sleep -Milliseconds 300
        }

        # Safety: never type unless ChatGPT's message box really has focus.
        if ([AP]::GetForegroundWindow() -ne $hwnd) { throw 'Could not bring ChatGPT to the front; nothing was sent.' }
        $focused = $UIA::FocusedElement
        if (-not $focused -or -not $focused.Current.ClassName.Contains('ProseMirror')) { throw 'Message box did not take focus; nothing was sent.' }

        # 3. Paste the message (replacing anything in the box) and send.
        [System.Windows.Forms.Clipboard]::SetText($message)
        $pasted = $false
        for ($try = 0; $try -lt 3 -and -not $pasted; $try++) {
            if ([AP]::GetForegroundWindow() -ne $hwnd) { throw 'Another window took the focus; nothing was sent.' }
            [System.Windows.Forms.SendKeys]::SendWait('^a')
            [System.Windows.Forms.SendKeys]::SendWait('^v')
            $pasted = Wait-BoxText $root $message $true
        }
        if (-not $pasted) { throw 'The message did not appear in the box; nothing was sent.' }
        if ([AP]::GetForegroundWindow() -ne $hwnd) { throw 'Another window took the focus; the message was typed but not sent.' }
        [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
        if (-not (Wait-BoxText $root $message $false)) { throw 'ChatGPT did not accept the message; it is still in the box.' }
    }
    finally {
        try {
            if ($null -ne $clipBackup) { [System.Windows.Forms.Clipboard]::SetText($clipBackup) }
            else { [System.Windows.Forms.Clipboard]::Clear() }
        } catch { }
        if ($wasMinimized) { [void][AP]::ShowWindow($hwnd, 6) }   # SW_MINIMIZE
        if ($prevFg -ne [IntPtr]::Zero -and $prevFg -ne $hwnd -and [AP]::IsWindow($prevFg)) { [void][AP]::Focus($prevFg) }
    }
}

# ---------------------------------------------------------------- one-shot mode

if ($PSBoundParameters.ContainsKey('SendOnce')) {
    $cfg = Load-Config
    $acc = if ($Account) { $cfg.accounts | Where-Object { $_.name -eq $Account } | Select-Object -First 1 } else { $cfg.accounts[0] }
    if (-not $acc) { "failed: no account named '$Account'"; exit 1 }
    try {
        Send-Message $acc $SendOnce
        Write-Log "Sent (one-shot) to $($acc.name): $SendOnce"
        'sent'
        exit 0
    } catch {
        Write-Log "FAILED (one-shot): $($_.Exception.Message)"
        "failed: $($_.Exception.Message)"
        exit 1
    }
}

# ---------------------------------------------------------------- single instance

# Opening the app again just shows the window of the one already running.
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\ChatGPTAutoPrompter', [ref]$createdNew)
$showSignal = New-Object System.Threading.EventWaitHandle($false, 'AutoReset', 'Local\DotPrompterShow')
if (-not $createdNew) { [void]$showSignal.Set(); exit 0 }

# ---------------------------------------------------------------- startup shortcut

$StartupLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'ChatGPT Auto Prompter.lnk'
function Set-StartWithWindows([bool]$on) {
    if ($on) {
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut($StartupLink)
        $lnk.TargetPath = Join-Path $env:WINDIR 'System32\wscript.exe'
        $lnk.Arguments = '"' + (Join-Path $AppDir 'Start-AutoPrompter.vbs') + '" -AutoStart'
        $lnk.WorkingDirectory = $AppDir
        $lnk.Save()
    } elseif (Test-Path $StartupLink) {
        Remove-Item $StartupLink -Force
    }
}

# ---------------------------------------------------------------- window

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
[void][AP]::SetCurrentProcessExplicitAppUserModelID('DotPrompter')   # own taskbar icon, not PowerShell's

$cfg = Load-Config
$script:Current    = $null    # account shown on the right
$script:Loading    = $false   # true while filling the fields, so that isn't taken for an edit
$script:Dirty      = $false
$script:Sending    = $false
$script:Quitting   = $false
$script:OnDialogOk = $null

$app = New-Object System.Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
$xaml = [IO.File]::ReadAllText((Join-Path $AppDir 'Window.xaml'))
$window = [System.Windows.Markup.XamlReader]::Parse($xaml)
$window.FontFamily = New-Object System.Windows.Media.FontFamily((New-Object Uri("$AppDir\fonts\")), './#Roboto, Segoe UI')
$ui = @{}
foreach ($m in [regex]::Matches($xaml, 'x:Name="(\w+)"')) {
    $el = $window.FindName($m.Groups[1].Value)   # null for names inside control templates
    if ($el) { $ui[$m.Groups[1].Value] = $el }
}
$ui.StartupCheck.IsChecked = $cfg.startWithWindows

$icon = New-Object System.Drawing.Icon((Join-Path $AppDir 'icon.ico'), 32, 32)
$window.Icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon($icon.Handle, [System.Windows.Int32Rect]::Empty, [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())

# ---- tray
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = $icon
$tray.Text = $AppName
$tray.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miShow     = $menu.Items.Add('Open')
$miStartAll = $menu.Items.Add('Start all')
$miStopAll  = $menu.Items.Add('Stop all')
[void]$menu.Items.Add('-')
$miExit     = $menu.Items.Add('Quit')
$tray.ContextMenuStrip = $menu

# ---------------------------------------------------------------- transcript

function Add-Bubble($entry) {
    # kind is sent (blue, right), example (grey, left), info or error (small centred line)
    $block = New-Object System.Windows.Controls.TextBlock
    $block.Text = $entry.text
    $block.TextWrapping = 'Wrap'
    if ($entry.kind -in 'sent', 'example') {
        $row = New-Object System.Windows.Controls.Border
        $row.CornerRadius = 20
        $row.Padding = '16,10'
        $row.Margin = '0,5'
        $row.MaxWidth = 520
        $row.Child = $block
        $row.HorizontalAlignment = if ($entry.kind -eq 'sent') { 'Right' } else { 'Left' }
        $row.Background = $window.Resources[$(if ($entry.kind -eq 'sent') { 'Blue' } else { 'Raised' })]
        $row.ToolTip = $entry.time
    } else {
        $row = $block
        $block.Text = "$($entry.time)  $($entry.text)"
        $block.FontSize = 13
        $block.TextAlignment = 'Center'
        $block.Margin = '0,6'
        $block.Foreground = $window.Resources[$(if ($entry.kind -eq 'error') { 'Red' } else { 'Muted' })]
    }
    [void]$ui.Transcript.Children.Add($row)
    while ($ui.Transcript.Children.Count -gt 200) { $ui.Transcript.Children.RemoveAt(0) }
    $ui.EmptyText.Visibility = 'Collapsed'
    $ui.Scroller.ScrollToEnd()
}

function Add-Entry($acc, [string]$kind, [string]$text) {
    $entry = [pscustomobject]@{ kind = $kind; text = $text; time = (Get-Date -Format 'HH:mm') }
    $acc.history.Add($entry)
    while ($acc.history.Count -gt 200) { $acc.history.RemoveAt(0) }
    if ($kind -ne 'example') {
        $prefix = switch ($kind) { 'error' { 'FAILED: ' } 'sent' { 'sent: ' } default { '' } }
        Write-Log "$($acc.name): $prefix$($text -replace '\s+', ' ')"
    }
    if ($acc -eq $script:Current) { Add-Bubble $entry }
}

# ---------------------------------------------------------------- behaviour

function Get-StatusText($acc) {
    if (-not $acc.active) { if ($acc.note) { return $acc.note } else { return 'Stopped' } }
    $left = $acc.nextSend - (Get-Date)
    if ($left.TotalSeconds -le 0) { return 'Waiting its turn' }
    if ($left.TotalHours -ge 1) { return 'Next in {0}:{1:00}:{2:00}' -f [math]::Floor($left.TotalHours), $left.Minutes, $left.Seconds }
    return 'Next in {0}:{1:00}' -f $left.Minutes, $left.Seconds
}

function Update-Status {
    foreach ($item in $ui.AccountList.Items) {
        $acc = $item.Tag.account
        $item.Tag.name.Text = $acc.name
        $item.Tag.status.Text = Get-StatusText $acc
        $item.Tag.dot.Fill = $window.Resources[$(if ($acc.note) { 'Red' } else { 'Blue' })]
        $item.Tag.dot.Visibility = if ($acc.note -or $acc.active) { 'Visible' } else { 'Hidden' }
        [System.Windows.Automation.AutomationProperties]::SetName($item, $acc.name)
    }
    if (-not $script:Sending) { $ui.StatusText.Text = Get-StatusText $script:Current }
    $ui.StartButton.Content = if ($script:Current.active) { 'Stop' } else { 'Start' }
    $ui.StartButton.Background = $window.Resources[$(if ($script:Current.active) { 'Raised' } else { 'Blue' })]
    $count = @($cfg.accounts | Where-Object { $_.active }).Count
    $tray.Text = "$AppName ($count of $($cfg.accounts.Count) running)"
}

function Add-AccountRow($acc) {
    $dot = New-Object System.Windows.Shapes.Ellipse
    $dot.Width = 10; $dot.Height = 10; $dot.Margin = '10,0,0,0'
    [System.Windows.Controls.DockPanel]::SetDock($dot, 'Right')
    $name = New-Object System.Windows.Controls.TextBlock
    $name.FontSize = 16
    $name.TextTrimming = 'CharacterEllipsis'
    $status = New-Object System.Windows.Controls.TextBlock
    $status.FontSize = 13
    $status.Foreground = $window.Resources['Muted']
    $text = New-Object System.Windows.Controls.StackPanel
    [void]$text.Children.Add($name); [void]$text.Children.Add($status)
    $row = New-Object System.Windows.Controls.DockPanel
    [void]$row.Children.Add($dot); [void]$row.Children.Add($text)
    $item = New-Object System.Windows.Controls.ListBoxItem
    $item.Content = $row
    $item.Tag = @{ account = $acc; name = $name; status = $status; dot = $dot }
    [void]$ui.AccountList.Items.Add($item)
    return $item
}

function Show-Account($acc) {
    $script:Current = $acc
    $script:Loading = $true
    $ui.NameBox.Text = $acc.name
    $ui.MessageBox.Text = $acc.message
    $ui.VaryCheck.IsChecked = $acc.autoVary
    $ui.TargetBox.Text = $acc.target
    $ui.MinBox.Text = $acc.minMinutes
    $ui.MaxBox.Text = $acc.maxMinutes
    $ui.RemoveButton.Visibility = if ($cfg.accounts.Count -gt 1) { 'Visible' } else { 'Collapsed' }
    $script:Loading = $false
    $ui.Transcript.Children.Clear()
    $ui.EmptyText.Visibility = 'Visible'
    foreach ($e in $acc.history) { Add-Bubble $e }
    Update-Status
}

function Set-NextSend($acc) {
    $seconds = $script:Rng.Next([int]$acc.minMinutes * 60, [int]$acc.maxMinutes * 60 + 1)
    $acc.nextSend = (Get-Date).AddSeconds($seconds)
}

function Do-Send($acc) {
    if ($script:Sending) { return }
    $script:Sending = $true
    $ui.StatusText.Text = if ($acc -eq $script:Current) { 'Sending...' } else { "Sending for $($acc.name)..." }
    Wait-Ui 50
    try {
        $text = New-UniqueMessage $acc.message $acc.target.Trim() $acc.autoVary $acc.recent
        Send-Message $acc $text
        $acc.note = ''
        Add-Entry $acc 'sent' $text
    } catch {
        $acc.note = 'Last send failed'
        Add-Entry $acc 'error' $_.Exception.Message
        $tray.ShowBalloonTip(5000, $AppName, "$($acc.name): $($_.Exception.Message)", 'Warning')
    } finally {
        if ($acc.active) { Set-NextSend $acc }
        $script:Sending = $false
        Update-Status
    }
}

function Set-Active($acc, [bool]$on) {
    if ($acc.active -eq $on) { return }
    $acc.active = $on
    $acc.running = $on
    $acc.note = ''
    $acc.nextSend = if ($on) { Get-Date } else { [datetime]::MaxValue }   # first send goes out right away
    Add-Entry $acc 'info' $(if ($on) { "Started, every $($acc.minMinutes) to $($acc.maxMinutes) min" } else { 'Stopped' })
    # Keep the PC awake while anything runs, and the screen too if the normal app is running (it can't be typed into when locked).
    $running = @($cfg.accounts | Where-Object { $_.active })
    $flags = 2147483648                                                         # ES_CONTINUOUS: back to normal
    if ($running.Count) { $flags += 1 }                                              # ES_SYSTEM_REQUIRED
    if ($running | Where-Object { -not $_.profile }) { $flags += 2 }                 # ES_DISPLAY_REQUIRED
    [void][AP]::SetThreadExecutionState([uint32]$flags)
    $script:Dirty = $true
    Update-Status
}

function Set-AllActive([bool]$on) { foreach ($a in @($cfg.accounts)) { Set-Active $a $on } }

function Show-Dialog([string]$title, [string]$text, [string]$okText, [bool]$withInput, [scriptblock]$onOk) {
    $ui.DialogTitle.Text = $title
    $ui.DialogText.Text = $text
    $ui.DialogOk.Content = $okText
    $ui.DialogInput.Text = ''
    $ui.DialogInput.Visibility = if ($withInput) { 'Visible' } else { 'Collapsed' }
    $script:OnDialogOk = $onOk
    $ui.Overlay.Visibility = 'Visible'
    $ui.Overlay.UpdateLayout()
    if ($withInput) { [void]$ui.DialogInput.Focus() } else { [void]$ui.DialogCancel.Focus() }
}
function Hide-Dialog { $ui.Overlay.Visibility = 'Collapsed'; $script:OnDialogOk = $null }

function Add-Account([string]$name) {
    $from = $script:Current
    $acc = New-Account @{
        name = $name; profile = [guid]::NewGuid().ToString('N').Substring(0, 12)
        autoVary = $from.autoVary; target = $from.target
        minMinutes = $from.minMinutes; maxMinutes = $from.maxMinutes
    }
    [void]$cfg.accounts.Add($acc)
    Save-Config $cfg
    (Add-AccountRow $acc).IsSelected = $true
    try {
        Open-ChatGPT $acc
        Add-Entry $acc 'info' "Sign in as $name in the ChatGPT window that is opening, then press Start here"
    } catch { Add-Entry $acc 'error' $_.Exception.Message }
}

function Remove-Account($acc) {
    if ($script:Sending -or $cfg.accounts.Count -lt 2) { return }
    Set-Active $acc $false
    $dir = Get-ProfileDir $acc   # empty for the normal ChatGPT app, which is only taken off the list
    $p = if ($dir) { Get-ChatGPTProcess $acc }
    if ($p) { & taskkill.exe /PID $p.Id /T /F | Out-Null; Wait-Ui 1500 }
    $cfg.accounts.Remove($acc)
    Save-Config $cfg
    foreach ($item in @($ui.AccountList.Items)) { if ($item.Tag.account -eq $acc) { $ui.AccountList.Items.Remove($item) } }
    $ui.AccountList.SelectedIndex = 0
    Wait-Ui 50
    try {
        if ($dir -and (Test-Path $dir)) { [AP]::DeleteTree("\\?\$dir") }
        Add-Entry $script:Current 'info' "$($acc.name) was removed"
    } catch { Add-Entry $script:Current 'error' "$($acc.name) was removed, but some files are still in ${dir}: $($_.Exception.Message)" }
}

function Save-Range([bool]$minChanged) {
    # Runs when a minutes box loses focus; anything that isn't a number goes back to the old value.
    $acc = $script:Current
    $min = 0; $max = 0
    if (-not [int]::TryParse($ui.MinBox.Text, [ref]$min)) { $min = $acc.minMinutes }
    if (-not [int]::TryParse($ui.MaxBox.Text, [ref]$max)) { $max = $acc.maxMinutes }
    $min = Limit-Minutes $min; $max = Limit-Minutes $max
    if ($min -gt $max) { if ($minChanged) { $max = $min } else { $min = $max } }
    $ui.MinBox.Text = $min; $ui.MaxBox.Text = $max
    if ($min -eq $acc.minMinutes -and $max -eq $acc.maxMinutes) { return }
    $acc.minMinutes = $min; $acc.maxMinutes = $max
    if ($acc.active -and $acc.nextSend -gt (Get-Date)) { Set-NextSend $acc }
    $script:Dirty = $true
    Update-Status
}

# Edits apply straight away, including while running.
$ui.NameBox.Add_TextChanged({
    if (-not $script:Loading -and $ui.NameBox.Text.Trim()) { $script:Current.name = $ui.NameBox.Text.Trim(); $script:Dirty = $true; Update-Status }
})
$ui.MessageBox.Add_TextChanged({ if (-not $script:Loading) { $script:Current.message = $ui.MessageBox.Text; $script:Dirty = $true } })
$ui.TargetBox.Add_TextChanged({ if (-not $script:Loading) { $script:Current.target = $ui.TargetBox.Text; $script:Dirty = $true } })
$varyChanged = { if (-not $script:Loading) { $script:Current.autoVary = [bool]$ui.VaryCheck.IsChecked; $script:Dirty = $true } }
$ui.VaryCheck.Add_Checked($varyChanged)
$ui.VaryCheck.Add_Unchecked($varyChanged)
$ui.MinBox.Add_LostKeyboardFocus({ Save-Range $true })
$ui.MaxBox.Add_LostKeyboardFocus({ Save-Range $false })

$ui.AccountList.Add_SelectionChanged({
    if ($ui.AccountList.SelectedItem) { Show-Account $ui.AccountList.SelectedItem.Tag.account }
})
$ui.AddButton.Add_Click({
    Show-Dialog 'Add account' 'Whose account is it? A separate ChatGPT window will open for them to sign in to.' 'Add' $true {
        $name = $ui.DialogInput.Text.Trim()
        if (-not $name) { return }
        if ($cfg.accounts | Where-Object { $_.name -eq $name }) { $ui.DialogText.Text = "There is already an account called $name."; return }
        Hide-Dialog
        Add-Account $name
    }
})
$ui.RemoveButton.Add_Click({
    $text = if ($script:Current.profile) { 'This closes their ChatGPT window and deletes their sign-in and local ChatGPT files from this PC. Their account itself is not affected.' }
            else { 'This only takes it off this list. Your normal ChatGPT app stays signed in and nothing is deleted.' }
    Show-Dialog "Remove $($script:Current.name)?" $text 'Remove' $false {
        Hide-Dialog
        Remove-Account $script:Current
    }
})
$ui.DialogOk.Add_Click({ if ($script:OnDialogOk) { & $script:OnDialogOk } })
$ui.DialogCancel.Add_Click({ Hide-Dialog })
$ui.Overlay.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { Hide-Dialog } })
$ui.DialogInput.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return' -and $script:OnDialogOk) { $e.Handled = $true; & $script:OnDialogOk } })

$ui.StartAllButton.Add_Click({ Set-AllActive $true })
$ui.StopAllButton.Add_Click({ Set-AllActive $false })
$ui.StartButton.Add_Click({ Set-Active $script:Current (-not $script:Current.active) })
$ui.SendButton.Add_Click({ Do-Send $script:Current })
$ui.OpenButton.Add_Click({ try { Show-ChatGPT $script:Current } catch { Add-Entry $script:Current 'error' $_.Exception.Message } })
$ui.DefaultButton.Add_Click({
    # Replacing the selection, rather than setting Text, keeps Ctrl+Z working.
    $ui.MessageBox.SelectAll()
    $ui.MessageBox.SelectedText = $AccountDefaults.message
    $ui.MessageBox.Select($ui.MessageBox.Text.Length, 0)
})
$ui.ExamplesButton.Add_Click({
    $acc = $script:Current
    $samples = 1..4 | ForEach-Object { New-MessageVariant $acc.message $acc.target.Trim() $acc.autoVary }
    Add-Entry $acc 'example' ("Examples (not sent)`n`n" + ($samples -join "`n`n"))
})
$startupChanged = {
    try {
        $on = [bool]$ui.StartupCheck.IsChecked
        Set-StartWithWindows $on
        $cfg.startWithWindows = $on
        $script:Dirty = $true
    } catch { Add-Entry $script:Current 'error' "Startup setting failed: $($_.Exception.Message)" }
}
$ui.StartupCheck.Add_Checked($startupChanged)
$ui.StartupCheck.Add_Unchecked($startupChanged)

# ---- title bar
$ui.MinButton.Add_Click({ $window.WindowState = 'Minimized' })
$ui.MaxButton.Add_Click({ $window.WindowState = if ($window.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' } })
$ui.CloseButton.Add_Click({ $window.Close() })
$window.Add_StateChanged({
    $max = $window.WindowState -eq 'Maximized'
    $ui.Root.Margin = if ($max) { '7' } else { '0' }   # a maximized window hangs slightly off screen
    $ui.MaxButton.Content = [string][char]$(if ($max) { 0xE923 } else { 0xE922 })
})
$window.Add_Closing({
    param($s, $e)
    if ($script:Quitting) { return }
    $e.Cancel = $true
    $window.Hide()
    $tray.ShowBalloonTip(3000, $AppName, 'Still running here. Right-click this icon to quit.', 'Info')
})

function Show-Window { $window.Show(); if ($window.WindowState -eq 'Minimized') { $window.WindowState = 'Normal' }; [void]$window.Activate() }
function Close-App {
    $script:Quitting = $true
    if ($script:Sending) { return }   # the timer finishes the job once the send is done
    Save-Config $cfg
    [void][AP]::SetThreadExecutionState([uint32]2147483648)
    $timer.Stop()
    $tray.Visible = $false
    $tray.Dispose()
    $app.Shutdown()
}
$miShow.Add_Click({ Show-Window })
$tray.Add_DoubleClick({ Show-Window })
$miStartAll.Add_Click({ Set-AllActive $true })
$miStopAll.Add_Click({ Set-AllActive $false })
$miExit.Add_Click({ Close-App })
$app.Add_SessionEnding({ $script:Quitting = $true; Save-Config $cfg })
$app.Add_DispatcherUnhandledException({ param($s, $e) $e.Handled = $true; Write-Log "ERROR: $($e.Exception.Message)" })

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [timespan]::FromSeconds(1)
$timer.Add_Tick({
    if ($showSignal.WaitOne(0)) { Show-Window }
    if ($script:Sending) { return }
    if ($script:Quitting) { Close-App; return }
    if ($script:Dirty) { $script:Dirty = $false; Save-Config $cfg }
    # One account per tick, longest-waiting first: they share the keyboard and clipboard.
    $now = Get-Date
    $due = $cfg.accounts | Where-Object { $_.active -and $_.nextSend -le $now } | Sort-Object nextSend | Select-Object -First 1
    if ($due) { Do-Send $due }
    Update-Status
})

$script:Current = $cfg.accounts[0]
foreach ($a in $cfg.accounts) { [void](Add-AccountRow $a) }
$ui.AccountList.SelectedIndex = 0
Write-Log 'App opened'
if ($AutoStart -or $cfg.startWithWindows) {
    foreach ($a in @($cfg.accounts | Where-Object { $_.running })) { Set-Active $a $true }
}
if (-not $AutoStart) { $window.Show() }
$timer.Start()
[void]$app.Run()
$mutex.ReleaseMutex()
