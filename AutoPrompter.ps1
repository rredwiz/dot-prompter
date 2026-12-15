# ChatGPT Auto Prompter
# Repeatedly sends one custom message to a chat (e.g. "Dot") in the ChatGPT desktop app.
# Windows PowerShell 5.1, no extra installs. Launch with Start-AutoPrompter.vbs (no console window).
#
#   -SendOnce "text"   send a single message and exit (for testing)
#   -AutoStart         start sending immediately (used by the Windows startup shortcut)

param(
    [string]$SendOnce,
    [switch]$AutoStart
)

$ErrorActionPreference = 'Stop'
$AppDir     = Split-Path -Parent $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $AppDir 'config.json'
$LogPath    = Join-Path $AppDir 'prompter.log'
$AppName    = 'ChatGPT Auto Prompter'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes

Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class AP {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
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
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }

    public static bool Focus(IntPtr h) {
        if (IsIconic(h)) ShowWindow(h, 9);            // SW_RESTORE
        IntPtr fg = GetForegroundWindow();
        uint fgThread = GetWindowThreadProcessId(fg, IntPtr.Zero);
        uint me = GetCurrentThreadId();
        bool attached = fgThread != 0 && fgThread != me && AttachThreadInput(me, fgThread, true);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        if (attached) AttachThreadInput(me, fgThread, false);
        return GetForegroundWindow() == h;
    }

    public static void Click(int x, int y) {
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

$DefaultConfig = [ordered]@{
    message          = 'Reminder check: have the cats been fed, and has Grandma been checked on? Reply with a short status.'
    target           = 'Dot'
    intervalMinutes  = 30
    startWithWindows = $false
    autoRunOnOpen    = $false
}

function Load-Config {
    $cfg = [ordered]@{}
    foreach ($k in @($DefaultConfig.Keys)) { $cfg[$k] = $DefaultConfig[$k] }
    if (Test-Path $ConfigPath) {
        try {
            $saved = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @($DefaultConfig.Keys)) {
                if ($null -ne $saved.$k) { $cfg[$k] = $saved.$k }
            }
        } catch { }
    }
    return $cfg
}

function Save-Config($cfg) {
    ($cfg | ConvertTo-Json) | Set-Content -Path $ConfigPath -Encoding UTF8
}

$script:LogBox = $null
function Write-Log([string]$text) {
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text
    try { Add-Content -Path $LogPath -Value $line -Encoding UTF8 } catch { }
    if ($script:LogBox) {
        $script:LogBox.Items.Insert(0, $line)
        while ($script:LogBox.Items.Count -gt 300) { $script:LogBox.Items.RemoveAt($script:LogBox.Items.Count - 1) }
    }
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

function Get-ChatGPTWindow {
    $p = Get-Process -Name ChatGPT -ErrorAction SilentlyContinue |
         Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1
    if ($p) { return $p.MainWindowHandle }
    return [IntPtr]::Zero
}

function Get-ClipboardTextSafe {
    try { if ([System.Windows.Forms.Clipboard]::ContainsText()) { return [System.Windows.Forms.Clipboard]::GetText() } } catch { }
    return $null
}

function Send-Prompt([string]$message, [string]$target) {
    if ([string]::IsNullOrWhiteSpace($message)) { throw 'The message is empty.' }

    $hwnd = Get-ChatGPTWindow
    if ($hwnd -eq [IntPtr]::Zero) { throw 'ChatGPT app is not open (or its window is closed to the tray). Open it and try again.' }

    $prevFg       = [AP]::GetForegroundWindow()
    $wasMinimized = [AP]::IsIconic($hwnd)
    $clipBackup   = Get-ClipboardTextSafe

    try {
        [void][AP]::Focus($hwnd)
        Start-Sleep -Milliseconds 400
        $root = $UIA::FromHandle($hwnd)

        # 1. Open the target chat from the sidebar (e.g. "Dot").
        if (-not [string]::IsNullOrWhiteSpace($target)) {
            $item = Find-Element $root (And-Cond (New-Cond $UIA::ControlTypeProperty $CT::ListItem) (New-Cond $UIA::NameProperty $target))
            if (-not $item) { throw "Couldn't find '$target' in the ChatGPT sidebar." }
            $btn = $item.FindFirst($Scope::Descendants, (New-Cond $UIA::ControlTypeProperty $CT::Button))
            if (-not $btn) { $btn = $item }
            $inv = $null
            if ($btn.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$inv)) { $inv.Invoke() }
            else { $r = $btn.Current.BoundingRectangle; [AP]::Click([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) }
            Start-Sleep -Milliseconds 1200
        }

        # 2. Find the message box and give it keyboard focus.
        $editCond = And-Cond (New-Cond $UIA::ControlTypeProperty $CT::Edit) (New-Cond $UIA::ClassNameProperty 'ProseMirror')
        $edit = Find-Element $root $editCond
        if (-not $edit) { throw "Couldn't find the message box in ChatGPT." }

        [void][AP]::Focus($hwnd)
        try { $edit.SetFocus() } catch { }
        Start-Sleep -Milliseconds 250
        if ([AP]::GetForegroundWindow() -ne $hwnd -or -not $UIA::FocusedElement.Current.ClassName.Contains('ProseMirror')) {
            $r = $edit.Current.BoundingRectangle
            [AP]::Click([int]($r.X + 40), [int]($r.Y + $r.Height / 2))
            Start-Sleep -Milliseconds 300
        }

        # Safety: never type unless ChatGPT's message box really has focus.
        if ([AP]::GetForegroundWindow() -ne $hwnd) { throw 'Could not bring ChatGPT to the front; nothing was sent.' }
        $focused = $UIA::FocusedElement
        if (-not $focused -or -not $focused.Current.ClassName.Contains('ProseMirror')) { throw 'Message box did not take focus; nothing was sent.' }

        # 3. Paste the exact message (replacing anything in the box) and send.
        [System.Windows.Forms.Clipboard]::SetText($message)
        [System.Windows.Forms.SendKeys]::SendWait('^a')
        [System.Windows.Forms.SendKeys]::SendWait('^v')
        Start-Sleep -Milliseconds 350
        [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
        Start-Sleep -Milliseconds 600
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
    try {
        Send-Prompt $SendOnce $cfg.target
        Write-Log "Sent (one-shot) to '$($cfg.target)': $SendOnce"
        'sent'
        exit 0
    } catch {
        Write-Log "FAILED (one-shot): $($_.Exception.Message)"
        "failed: $($_.Exception.Message)"
        exit 1
    }
}

# ---------------------------------------------------------------- single instance

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\ChatGPTAutoPrompter', [ref]$createdNew)
if (-not $createdNew) {
    [void][System.Windows.Forms.MessageBox]::Show('ChatGPT Auto Prompter is already running (check the tray, near the clock).', $AppName)
    exit 0
}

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

# ---------------------------------------------------------------- UI

[System.Windows.Forms.Application]::EnableVisualStyles()
$cfg = Load-Config

$font = New-Object System.Drawing.Font('Segoe UI', 10)
$form = New-Object System.Windows.Forms.Form
$form.Text = $AppName
$form.ClientSize = New-Object System.Drawing.Size(560, 560)
$form.MinimumSize = New-Object System.Drawing.Size(480, 480)
$form.StartPosition = 'CenterScreen'
$form.Font = $font
$form.Icon = [System.Drawing.SystemIcons]::Information

function Add-Label($text, $x, $y) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text; $l.AutoSize = $true; $l.Location = New-Object System.Drawing.Point($x, $y)
    $form.Controls.Add($l); return $l
}

Add-Label 'Message to send (the exact same text every time):' 14 12 | Out-Null
$txtMsg = New-Object System.Windows.Forms.TextBox
$txtMsg.Multiline = $true; $txtMsg.ScrollBars = 'Vertical'; $txtMsg.AcceptsReturn = $true
$txtMsg.Location = New-Object System.Drawing.Point(14, 36)
$txtMsg.Size = New-Object System.Drawing.Size(532, 110)
$txtMsg.Anchor = 'Top,Left,Right'
$txtMsg.Text = $cfg.message
$form.Controls.Add($txtMsg)

Add-Label 'Send to chat:' 14 160 | Out-Null
$txtTarget = New-Object System.Windows.Forms.TextBox
$txtTarget.Location = New-Object System.Drawing.Point(110, 157); $txtTarget.Width = 120
$txtTarget.Text = $cfg.target
$form.Controls.Add($txtTarget)

Add-Label 'Every' 250 160 | Out-Null
$numInterval = New-Object System.Windows.Forms.NumericUpDown
$numInterval.Location = New-Object System.Drawing.Point(296, 157); $numInterval.Width = 70
$numInterval.Minimum = 1; $numInterval.Maximum = 1440; $numInterval.DecimalPlaces = 0
$numInterval.Value = [decimal][math]::Max(1, [math]::Min(1440, [int]$cfg.intervalMinutes))
$form.Controls.Add($numInterval)
Add-Label 'minutes' 372 160 | Out-Null

$chkStartup = New-Object System.Windows.Forms.CheckBox
$chkStartup.Text = 'Start with Windows and begin sending automatically'
$chkStartup.AutoSize = $true; $chkStartup.Location = New-Object System.Drawing.Point(14, 194)
$chkStartup.Checked = [bool]$cfg.startWithWindows
$form.Controls.Add($chkStartup)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = 'Start'; $btnStart.Location = New-Object System.Drawing.Point(14, 228); $btnStart.Size = New-Object System.Drawing.Size(120, 34)
$form.Controls.Add($btnStart)

$btnNow = New-Object System.Windows.Forms.Button
$btnNow.Text = 'Send now'; $btnNow.Location = New-Object System.Drawing.Point(144, 228); $btnNow.Size = New-Object System.Drawing.Size(120, 34)
$form.Controls.Add($btnNow)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.AutoSize = $true; $lblStatus.Location = New-Object System.Drawing.Point(278, 236)
$lblStatus.Text = 'Stopped'
$form.Controls.Add($lblStatus)

Add-Label 'Log:' 14 276 | Out-Null
$lst = New-Object System.Windows.Forms.ListBox
$lst.Location = New-Object System.Drawing.Point(14, 298)
$lst.Size = New-Object System.Drawing.Size(532, 220)
$lst.Anchor = 'Top,Bottom,Left,Right'
$lst.HorizontalScrollbar = $true
$form.Controls.Add($lst)
$script:LogBox = $lst

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.AutoSize = $true; $lblHint.Location = New-Object System.Drawing.Point(14, 528)
$lblHint.Anchor = 'Bottom,Left'
$lblHint.ForeColor = [System.Drawing.Color]::Gray
$lblHint.Text = 'Closing this window keeps it running in the tray. Right-click the tray icon to quit.'
$form.Controls.Add($lblHint)

# ---- tray icon
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = [System.Drawing.SystemIcons]::Information
$tray.Text = $AppName
$tray.Visible = $true
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$miShow  = $menu.Items.Add('Open')
$miStart = $menu.Items.Add('Start')
$miNow   = $menu.Items.Add('Send now')
[void]$menu.Items.Add('-')
$miExit  = $menu.Items.Add('Quit')
$tray.ContextMenuStrip = $menu

# ---- state
$script:Running  = $false
$script:NextSend = [datetime]::MaxValue
$script:Sending  = $false
$script:Quitting = $false

function Save-FromUI {
    $cfg.message          = $txtMsg.Text
    $cfg.target           = $txtTarget.Text.Trim()
    $cfg.intervalMinutes  = [int]$numInterval.Value
    $cfg.startWithWindows = $chkStartup.Checked
    $cfg.autoRunOnOpen    = $chkStartup.Checked
    Save-Config $cfg
}

function Do-Send {
    if ($script:Sending) { return }
    $script:Sending = $true
    $lblStatus.Text = 'Sending...'
    [System.Windows.Forms.Application]::DoEvents()
    try {
        Send-Prompt $txtMsg.Text $txtTarget.Text.Trim()
        Write-Log "Sent to '$($txtTarget.Text.Trim())'"
    } catch {
        Write-Log "FAILED: $($_.Exception.Message)"
        $tray.ShowBalloonTip(5000, $AppName, "Couldn't send: $($_.Exception.Message)", 'Warning')
    } finally {
        $script:Sending = $false
    }
}

function Set-Running([bool]$on) {
    $script:Running = $on
    if ($on) {
        Save-FromUI
        # Keep the PC and screen awake while running (Windows can't type into a locked/asleep PC).
        [void][AP]::SetThreadExecutionState([uint32]2147483651)   # ES_CONTINUOUS | ES_SYSTEM_REQUIRED | ES_DISPLAY_REQUIRED
        $btnStart.Text = 'Stop'; $miStart.Text = 'Stop'
        $txtMsg.ReadOnly = $true; $txtTarget.ReadOnly = $true; $numInterval.Enabled = $false
        Write-Log "Started: every $([int]$numInterval.Value) min to '$($txtTarget.Text.Trim())'"
        Do-Send
        $script:NextSend = (Get-Date).AddMinutes([double]$numInterval.Value)
    } else {
        [void][AP]::SetThreadExecutionState([uint32]2147483648)   # ES_CONTINUOUS: back to normal
        $btnStart.Text = 'Start'; $miStart.Text = 'Start'
        $txtMsg.ReadOnly = $false; $txtTarget.ReadOnly = $false; $numInterval.Enabled = $true
        $script:NextSend = [datetime]::MaxValue
        $lblStatus.Text = 'Stopped'
        $tray.Text = "$AppName (stopped)"
        Write-Log 'Stopped'
    }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.Add_Tick({
    if (-not $script:Running -or $script:Sending) { return }
    $now = Get-Date
    if ($now -ge $script:NextSend) {
        Do-Send
        $script:NextSend = (Get-Date).AddMinutes([double]$numInterval.Value)
    }
    $left = $script:NextSend - (Get-Date)
    if ($left.TotalSeconds -lt 0) { $left = [timespan]::Zero }
    $txt = 'Running - next send in {0:hh\:mm\:ss}' -f $left
    $lblStatus.Text = $txt
    $tray.Text = ("$AppName`n$txt").Substring(0, [math]::Min(63, ("$AppName`n$txt").Length))
})
$timer.Start()

$toggle = { Set-Running (-not $script:Running) }
$btnStart.Add_Click($toggle)
$miStart.Add_Click($toggle)
$btnNow.Add_Click({ Save-FromUI; Do-Send })
$miNow.Add_Click({ Do-Send })
$showForm = { $form.Show(); $form.WindowState = 'Normal'; $form.Activate() }
$miShow.Add_Click($showForm)
$tray.Add_DoubleClick($showForm)
$chkStartup.Add_CheckedChanged({
    try { Set-StartWithWindows $chkStartup.Checked; Save-FromUI
          Write-Log ($(if ($chkStartup.Checked) { 'Will start with Windows' } else { 'Removed from Windows startup' })) }
    catch { Write-Log "Startup setting failed: $($_.Exception.Message)" }
})
$miExit.Add_Click({ $script:Quitting = $true; $form.Close() })

$form.Add_FormClosing({
    param($s, $e)
    if (-not $script:Quitting -and $e.CloseReason -eq 'UserClosing') {
        $e.Cancel = $true
        $form.Hide()
        $tray.ShowBalloonTip(3000, $AppName, 'Still running here. Right-click this icon to quit.', 'Info')
        return
    }
    Save-FromUI
    [void][AP]::SetThreadExecutionState([uint32]2147483648)
    $timer.Stop()
    $tray.Visible = $false
    $tray.Dispose()
})

Write-Log 'App opened'
if ($AutoStart -or $cfg.autoRunOnOpen) {
    $form.Add_Shown({ Set-Running $true; if ($AutoStart) { $form.Hide() } })
}

[System.Windows.Forms.Application]::Run($form)
$mutex.ReleaseMutex()
