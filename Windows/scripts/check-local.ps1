param(
    [Parameter(Mandatory)] [string] $Executable,
    [Parameter(Mandatory)] [string] $OutDirectory,
    [string] $Harness = 'Kimi Code',
    [string] $Message = 'Add the install steps to the readme'
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
New-Item -ItemType Directory -Force $OutDirectory | Out-Null
$OutDirectory = (Resolve-Path $OutDirectory).Path
$Name = 'local'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
public static class LocalDesktop {
    public delegate bool WindowVisitor(IntPtr window, IntPtr data);
    [DllImport("user32.dll")] public static extern bool EnumWindows(WindowVisitor visit, IntPtr data);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr window, StringBuilder name, int size);

    // Visible console windows: the classic console's and Windows Terminal's, which hosts consoles where it is the
    // default terminal.
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr window, StringBuilder text, int size);

    public static int ConsoleWindows() { return ConsoleTitles().Length; }

    // The titles of the visible console windows, for the summary.
    public static string[] ConsoleTitles() {
        System.Collections.Generic.List<string> titles = new System.Collections.Generic.List<string>();
        EnumWindows((window, data) => {
            if (IsWindowVisible(window)) {
                StringBuilder name = new StringBuilder(256);
                GetClassName(window, name, name.Capacity);
                string type = name.ToString();
                if (type == "ConsoleWindowClass" || type == "CASCADIA_HOSTING_WINDOW_CLASS") {
                    StringBuilder title = new StringBuilder(512);
                    GetWindowText(window, title, title.Capacity);
                    titles.Add(type + ": " + title.ToString());
                }
            }
            return true;
        }, IntPtr.Zero);
        return titles.ToArray();
    }

    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint type);

    public static void Press(byte key) {
        byte scan = (byte)MapVirtualKey(key, 0);
        keybd_event(key, scan, 0, UIntPtr.Zero);
        Thread.Sleep(40);
        keybd_event(key, scan, 2, UIntPtr.Zero);
        Thread.Sleep(120);
    }

    // Windows lets a process bring a window forward only after input of its own; Alt counts.
    public static bool BringForward(IntPtr window) {
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
        SetForegroundWindow(window);
        Thread.Sleep(300);
        return GetForegroundWindow() == window;
    }
}
'@

$UIA = [System.Windows.Automation.AutomationElement]
$Scope = [System.Windows.Automation.TreeScope]
$Types = [System.Windows.Automation.ControlType]

function Save-Screen([string] $file) {
    $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $OutDirectory "$Name-$file.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $graphics.Dispose()
    $bitmap.Dispose()
}

function Read-Events {
    if (Test-Path $eventLog) { @(Get-Content $eventLog -Encoding UTF8) } else { @() }
}

function Wait-For([scriptblock] $condition, [int] $seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        $value = try { & $condition } catch { $null }
        if ($value) { return $value }
        Start-Sleep -Milliseconds 250
    }
    return $null
}

function Find-Named($root, [string] $text, $type) {
    $conditions = @(
        (New-Object System.Windows.Automation.PropertyCondition($UIA::NameProperty, $text)),
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, $type)))
    $root.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.AndCondition($conditions)))
}

function Find-Typed($root, $type) {
    $root.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, $type)))
}

function Find-Field($root) {
    $root.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, $Types::Edit)),
        (New-Object System.Windows.Automation.NotCondition((New-Object System.Windows.Automation.PropertyCondition(
            $UIA::NameProperty, 'Search tasks')))))))
}

function Find-Folded($root) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($UIA::IsTogglePatternAvailableProperty, $true)
    $found = @($root.FindAll($Scope::Descendants, $condition) | Where-Object { $_.Current.ClassName -eq 'ToggleButton' })
    $script:summary.toggles = @($found | ForEach-Object { $_.Current.Name }) -join ' | '
    $found | Where-Object {
        $_.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -eq 'Off'
    } | Select-Object -First 1
}

function Find-Text($root, [string] $text) {
    $condition = New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, $Types::Text)
    @($root.FindAll($Scope::Descendants, $condition)) | Where-Object { $_.Current.Name -like "*$text*" } |
        Select-Object -First 1
}

function Find-InApp([string] $text, $type) {
    $windows = $UIA::RootElement.FindAll($Scope::Children,
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ProcessIdProperty, $script:process.Id)))
    foreach ($window in $windows) {
        $found = Find-Named $window $text $type
        if ($found) { return $found }
    }
    return $null
}

function Invoke-Element($element) {
    if ($element.GetSupportedPatterns() -contains [System.Windows.Automation.TogglePattern]::Pattern) {
        $element.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    } else {
        $element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
}

function Choose-FromMenu($root, [string] $control, [string] $item, [string] $event) {
    Wait-For {
        if ((Read-Events) -contains $event) { return $true }
        $button = Find-Named $root $control $Types::Button
        if (-not $button) { return $false }
        Invoke-Element $button
        $entry = Wait-For { Find-InApp $item $Types::MenuItem } 3
        if ($entry) { Invoke-Element $entry }
        (Read-Events) -contains $event } 20
}

function Select-Named($root, [string] $text) {
    $item = Find-Named $root $text $Types::ListItem
    if (-not $item) { return $false }
    $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    return $true
}

function Use-GitForEdit {
    $edits = Join-Path $env:APPDATA 'npm\node_modules\yardlet-fake-harness\edits.log'
    if (-not (Test-Path $edits)) { return 'the stand-in wrote no file' }
    $folder = (Get-Content $edits | Select-Object -Last 1).Trim()
    $readme = Join-Path $folder 'README.md'
    $edited = [IO.File]::ReadAllText($readme)
    [IO.File]::WriteAllText($readme, "# Project`n`nA project.`n")
    & git -C $folder init -q 2>&1 | Out-Null
    & git -C $folder -c user.name=QA -c user.email=qa@example.invalid -c core.autocrlf=false add README.md 2>&1 | Out-Null
    & git -C $folder -c user.name=QA -c user.email=qa@example.invalid commit -q -m 'Before the edit' 2>&1 | Out-Null
    [IO.File]::WriteAllText($readme, $edited)
    return "git $LASTEXITCODE in $folder"
}

function Check-SidePanels($root) {
    $script:summary.reviewRepository = Use-GitForEdit
    $panel = Wait-For { Find-Named $root 'Show side panel' $Types::Button } 10
    if (-not $panel) { return 'no side panel button in the header' }
    Invoke-Element $panel
    if (-not (Wait-For { (Read-Events) -contains 'side panel: new tab' } 10)) { return 'the side panel did not open' }
    Start-Sleep -Milliseconds 500
    Save-Screen 'side-panel'
    $review = Wait-For { Find-Named $root 'Review' $Types::Button } 10
    if (-not $review) { return 'no Review in the side panel' }
    Invoke-Element $review
    if (-not (Wait-For { (Read-Events) -contains 'side panel: review' } 10)) { return 'Review did not open' }
    $script:summary.reviewPanel = "$(Wait-For { Read-Events | Where-Object { $_ -like 'review: *' } | Select-Object -Last 1 } 30)"
    if ($script:summary.reviewPanel -ne 'review: 1 files, unstaged') { return "Review read $($script:summary.reviewPanel)" }
    Start-Sleep -Seconds 1
    Save-Screen 'review-panel'
    if (-not (Choose-FromMenu $root 'Open panel' 'Files' 'side panel: files')) { return 'Files did not open from the add menu' }
    $script:summary.filesPanel = "$(Wait-For { Read-Events | Where-Object { $_ -match '^files: \d+$' } | Select-Object -Last 1 } 30)"
    Start-Sleep -Seconds 1
    Save-Screen 'files-panel'
    $readme = Wait-For { Find-Named $root 'README.md' $Types::Button } 10
    if (-not $readme) { return 'README.md is not listed in Files' }
    Invoke-Element $readme
    if (-not (Wait-For { (Read-Events) -contains 'files preview: README.md' } 15)) { return 'README.md did not open in Files' }
    Start-Sleep -Seconds 1
    Save-Screen 'files-preview'
    try {
        $transform = $root.GetCurrentPattern([System.Windows.Automation.TransformPattern]::Pattern)
        $bounds = $root.Current.BoundingRectangle
        $transform.Resize(760, 640)
        Start-Sleep -Seconds 1
        Save-Screen 'files-panel-narrow'
        $transform.Resize($bounds.Width, $bounds.Height)
        Start-Sleep -Milliseconds 500
    } catch {
        $script:summary.sidePanelResize = "$_"
    }
    $close = Wait-For { Find-Named $root 'Close panel' $Types::Button } 10
    if (-not $close) { return 'no Close panel in the side panel' }
    Invoke-Element $close
    if (-not (Wait-For { (Read-Events) -contains 'side panel: closed' } 10)) { return 'the side panel did not close' }
    $gone = Wait-For { -not (Find-Named $root 'Close panel' $Types::Button) } 10
    Start-Sleep -Seconds 1
    Save-Screen 'side-panel-closed'
    if (-not $gone) { return 'the panel stayed on screen after it closed' }
    return 'review and files'
}

function Open-App([string] $label) {
    $script:eventLog = Join-Path $OutDirectory "$Name-$label-events.log"
    $env:YARDLET_QA_EVENT_LOG = $script:eventLog
    $env:YARDLET_QA_LOG_CONTENTS = '1'
    $script:process = Start-Process -FilePath $Executable -WorkingDirectory (Split-Path $Executable) -PassThru `
        -RedirectStandardError (Join-Path $OutDirectory "$Name-$label-stderr.txt") `
        -RedirectStandardOutput (Join-Path $OutDirectory "$Name-$label-stdout.txt")
    $shown = Wait-For { $script:process.Refresh(); $script:process.HasExited -or $script:process.MainWindowHandle -ne [IntPtr]::Zero } 90
    if ($script:process.HasExited -or -not $shown) { Finish "$label`: no window" }
    if (-not (Wait-For { (Read-Events) -contains 'ready' } 30)) { Finish "$label`: not ready" }
    [void][LocalDesktop]::BringForward($script:process.MainWindowHandle)
    return $UIA::FromHandle($script:process.MainWindowHandle)
}

function Finish([string] $result) {
    $summary.result = $result
    $summary.events = (Read-Events) -join ' | '
    Save-Screen 'end'
    if ($script:process -and -not $script:process.HasExited) { $script:process.Kill() }
    $summary | ConvertTo-Json | Set-Content (Join-Path $OutDirectory "$Name-summary.json") -Encoding UTF8
    $summary | ConvertTo-Json
    if ($result -ne 'answered, kept and stopped') { exit 1 }
    exit 0
}

$summary = [ordered]@{ name = $Name }
$process = $null
$quiet = [LocalDesktop]::ConsoleWindows()
$control = Start-Process -FilePath cmd.exe -ArgumentList '/c', 'ping -n 4 127.0.0.1 > nul' -PassThru
$summary.consoleWindowsWithControl = Wait-For { $count = [LocalDesktop]::ConsoleWindows(); if ($count -gt $quiet) { $count } } 10
$control.WaitForExit()
Start-Sleep -Seconds 2
if (-not $summary.consoleWindowsWithControl) { Finish 'the count saw no console window for the control' }
$summary.consoleWindowsBefore = [LocalDesktop]::ConsoleWindows()
$summary.consoleTitlesBefore = @([LocalDesktop]::ConsoleTitles()) -join ' | '
$main = Open-App 'first'

if (-not (Wait-For { Select-Named $main 'Home' } 15)) { Finish 'no Home item' }
$listed = Wait-For { Read-Events | Where-Object { $_ -like "new task harnesses: *$Harness*" } | Select-Object -Last 1 } 60
$summary.harnesses = "$(Read-Events | Where-Object { $_ -like 'new task harnesses: *' } | Select-Object -Last 1)"
if (-not $listed) { Finish "$Harness is not listed" }
if (-not (Choose-FromMenu $main 'Harness' $Harness "new task harness: $Harness")) { Finish "$Harness cannot be chosen" }
if (-not (Choose-FromMenu $main 'Project' 'Chat (no project)' 'new task place: chat')) { Finish 'no chat to start in' }
$prompt = Wait-For { Find-Field $main } 10
if (-not $prompt) { Finish 'no message field' }
$prompt.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Message)
$send = Wait-For { $button = Find-Named $main 'Start task' $Types::Button; if ($button -and $button.Current.IsEnabled) { $button } } 10
if (-not $send) { Finish 'no Start task in the composer' }
Save-Screen 'new-task'
$send.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
[void](Wait-For { (Read-Events) -contains 'new task started' } 60)
$started = Wait-For { Read-Events | Where-Object { $_ -eq 'new task started' -or $_ -like 'new task: *' } | Select-Object -Last 1 } 30
if (-not ((Read-Events) -contains 'new task started')) { Finish 'the task did not start' }
$summary.showing = "$(Wait-For { Read-Events | Where-Object { $_ -like 'showing: *' } | Select-Object -Last 1 } 20)"

$allow = Wait-For { Find-Named $main 'Allow' $Types::Button } 60
if (-not $allow) { Finish 'no request card' }
Save-Screen 'request'
$summary.consoleWindowsWhileRunning = [LocalDesktop]::ConsoleWindows()
$summary.consoleTitlesWhileRunning = @([LocalDesktop]::ConsoleTitles()) -join ' | '
if ($summary.consoleWindowsWhileRunning -gt $summary.consoleWindowsBefore) { Finish 'a console window opened' }
$allow.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
if (-not (Wait-For { (Read-Events) -contains 'answered: Allow' } 10)) { Finish 'not answered' }
$summary.streamed = [bool](Wait-For { Read-Events | Where-Object { $_ -like 'answer streaming: Done. I updated*' } } 30)
$answer = Wait-For { Read-Events | Where-Object { $_ -like 'answer: Done. I updated*' } | Select-Object -Last 1 } 30
$summary.answer = "$answer"
if (-not $answer) { Finish 'no answer' }
Start-Sleep -Seconds 1
Save-Screen 'answered'
$opened = @()
$diffLine = $null
for ($try = 0; $try -lt 8; $try++) {
    $diffLine = Wait-For { Find-Text $main 'npm install' } 1
    if ($diffLine) { break }
    $folded = Find-Folded $main
    if (-not $folded) { break }
    $opened += $folded.Current.Name
    $folded.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    Start-Sleep -Milliseconds 500
}
$summary.opened = $opened -join ' | '
Save-Screen 'file-change'
if (-not $diffLine) { Finish 'the file change did not open to its diff' }
$summary.fileChange = "$($diffLine.Current.Name)"
$summary.sidePanels = Check-SidePanels $main
if ($summary.sidePanels -ne 'review and files') { Finish "side panels: $($summary.sidePanels)" }
Start-Sleep -Seconds 3
$process.Kill()
$process.WaitForExit()

$main = Open-App 'again'
$summary.showingAgain = "$(Wait-For { Read-Events | Where-Object { $_ -like 'showing: *' } | Select-Object -Last 1 } 20)"
$kept = Wait-For { Read-Events | Where-Object { $_ -like 'answer: Done. I updated*' } | Select-Object -Last 1 } 30
$summary.kept = "$kept"
Save-Screen 'again'
if (-not $kept) { Finish 'the answer was not kept' }
$summary.panelStayedClosed = -not (Find-Named $main 'Close panel' $Types::Button)
if (-not $summary.panelStayedClosed) { Finish 'the closed panel came back after the restart' }

$standIn = Join-Path $env:APPDATA 'npm\node_modules\yardlet-fake-harness'
$cancels = Join-Path $standIn 'cancels.log'
Remove-Item $cancels -ErrorAction SilentlyContinue
$composer = Wait-For { Find-Field $main } 10
if (-not $composer) { Finish 'no composer' }
$composer.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue('Stop before the edit')
[void][LocalDesktop]::BringForward($process.MainWindowHandle)
$composer.SetFocus()
[LocalDesktop]::Press(0x0D)
if (-not (Wait-For { Find-Named $main 'Allow' $Types::Button } 60)) { Finish 'no request card in the second turn' }
$stop = Wait-For { Find-Named $main 'Stop' $Types::Button } 10
if (-not $stop) { Finish 'no Stop while the turn ran' }
Save-Screen 'stop'
$stop.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
$summary.cancelled = [bool](Wait-For { Test-Path $cancels } 15)
if (-not $summary.cancelled) { Finish 'the stand-in got no session/cancel' }
$summary.stopped = [bool](Wait-For { -not (Find-Named $main 'Stop' $Types::Button) } 20)
Save-Screen 'stopped'
if (-not $summary.stopped) { Finish 'the turn did not end after Stop' }
$standInID = [int](Get-Content (Join-Path $standIn 'cli.pid'))
$summary.standInRunning = [bool](Get-Process -Id $standInID -ErrorAction SilentlyContinue)
if (-not $summary.standInRunning) { Finish 'Stop ended the harness' }
Finish 'answered, kept and stopped'
