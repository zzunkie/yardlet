param(
    [Parameter(Mandatory)] [string] $Executable,
    [Parameter(Mandatory)] [string] $Link,
    [Parameter(Mandatory)] [string] $OutDirectory,
    [string] $Task = 'Fix the footer links',
    [string] $Message = 'Point the links at the docs',
    [string] $NewTask = 'Tidy the release checklist',
    [string] $InlineTask = 'Summarize the crash reports'
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
New-Item -ItemType Directory -Force $OutDirectory | Out-Null
$OutDirectory = (Resolve-Path $OutDirectory).Path
$Name = 'remote'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
public static class RemoteDesktop {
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

function Find-InApp([string] $text, $type) {
    $windows = $UIA::RootElement.FindAll($Scope::Children,
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ProcessIdProperty, $process.Id)))
    foreach ($window in $windows) {
        $found = Find-Named $window $text $type
        if ($found) { return $found }
    }
    return $null
}

function Find-Field($root) {
    $root.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)),
        (New-Object System.Windows.Automation.NotCondition((New-Object System.Windows.Automation.PropertyCondition(
            $UIA::NameProperty, 'Search tasks')))))))
}

function Find-Item($root, [string] $text) {
    $items = $root.FindAll($Scope::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))
    foreach ($item in $items) {
        if ($item.Current.Name -like "*$text*") { return $item }
        $inner = $item.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.PropertyCondition($UIA::NameProperty, $text)))
        if ($inner) { return $item }
    }
    return $null
}

function Test-Selected($item) {
    if (-not $item) { return $false }
    try { $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected } catch { $false }
}

function Select-Section($root, [string] $text) {
    $item = $root.FindFirst($Scope::Descendants, (New-Object System.Windows.Automation.AndCondition(@(
        (New-Object System.Windows.Automation.PropertyCondition($UIA::NameProperty, $text)),
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem))))))
    if (-not $item) { return $false }
    $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    return $true
}

function Select-Item($item) {
    try {
        $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    } catch {
        $item.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
}

function Finish([string] $result) {
    $summary.result = $result
    $summary.events = (Read-Events) -join ' | '
    if (Test-Path $standardError) { $summary.standardError = (Get-Content $standardError -Tail 20) -join "`n" }
    Save-Screen 'end'
    if ($process -and -not $process.HasExited) { $process.Kill() }
    $summary | ConvertTo-Json | Set-Content (Join-Path $OutDirectory "$Name-summary.json") -Encoding UTF8
    $summary | ConvertTo-Json
    if ($result -ne 'answered') { exit 1 }
    if ($summary.Contains('hostWindowKeptOwnSelection') -and -not $summary.hostWindowKeptOwnSelection) { exit 1 }
    if ($summary.Contains('mainKeptOwnSelection') -and -not $summary.mainKeptOwnSelection) { exit 1 }
    exit 0
}

$summary = [ordered]@{ name = $Name }
$eventLog = Join-Path $OutDirectory "$Name-events.log"
$env:YARDLET_QA_EVENT_LOG = $eventLog
$env:YARDLET_QA_LOG_CONTENTS = '1'
$standardError = Join-Path $OutDirectory "$Name-stderr.txt"
$started = Get-Date
$process = Start-Process -FilePath $Executable -WorkingDirectory (Split-Path $Executable) -PassThru `
    -RedirectStandardError $standardError -RedirectStandardOutput (Join-Path $OutDirectory "$Name-stdout.txt")
$shown = Wait-For { $process.Refresh(); $process.HasExited -or $process.MainWindowHandle -ne [IntPtr]::Zero } 90
if ($process.HasExited -or -not $shown) { Finish 'no window' }
if (-not (Wait-For { (Read-Events) -contains 'ready' } 30)) { Finish 'not ready' }
$main = $UIA::FromHandle($process.MainWindowHandle)
[void][RemoteDesktop]::BringForward($process.MainWindowHandle)

$summary.connectTries = 0
$field = $null
$deadline = (Get-Date).AddSeconds(30)
while (-not $field -and (Get-Date) -lt $deadline) {
    $summary.connectTries += 1
    $chosen = Wait-For { $found = Find-Named $main 'Settings' ([System.Windows.Automation.ControlType]::Button)
        if ($found) { Select-Item $found; $true } } 10
    if (-not $chosen) { Finish 'no Settings item' }
    [void](Wait-For { Select-Section $main 'Remote' } 5)
    $field = Wait-For { Find-Named $main 'Connection link' ([System.Windows.Automation.ControlType]::Edit) } 4
}
$summary.uiaAnswerSeconds = [math]::Round((Measure-Command { try { [void]$main.FindFirst($Scope::Children, [System.Windows.Automation.Condition]::TrueCondition) } catch {} }).TotalSeconds, 2)
if (-not $field) { Finish 'no link field' }
$field.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Link)
$button = Wait-For { Find-Named $main 'Connect' ([System.Windows.Automation.ControlType]::Button) } 10
if (-not $button) { Finish 'no Connect button' }
Save-Screen 'connect'
$button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
$paired = Wait-For { Read-Events | Where-Object { $_ -like 'remote paired: *' -or $_ -like 'remote pairing failed: *' } } 60
$summary.paired = "$paired"
if (-not $paired -or "$paired" -like 'remote pairing failed: *') { Finish 'not paired' }
$summary.pairedSeconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)

$hostName = ("$paired" -replace '^remote paired: ', '')
$hostWindow = Wait-For {
    $UIA::RootElement.FindFirst($Scope::Children, (New-Object System.Windows.Automation.AndCondition(@(
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ProcessIdProperty, $process.Id)),
        (New-Object System.Windows.Automation.PropertyCondition($UIA::NameProperty, $hostName))))))
} 20
if (-not $hostWindow) { Finish 'no host window' }
$connected = Wait-For { Read-Events | Where-Object { $_ -like 'remote connection: Connected*' } | Select-Object -Last 1 } 60
$summary.connection = "$connected"
if (-not $connected) { Finish 'not connected' }
$tasks = Wait-For { Read-Events | Where-Object { $_ -match '^remote tasks: [1-9]' } | Select-Object -Last 1 } 30
$summary.tasks = "$tasks"
if (-not $tasks) { Finish 'no tasks' }
[void][RemoteDesktop]::BringForward($process.MainWindowHandle)
$heading = Wait-For { $main.FindAll($Scope::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button))) |
    Where-Object { $_.Current.Name -like "$hostName, Connected*" } | Select-Object -First 1 } 20
$summary.mainHostHeading = if ($heading) { $heading.Current.Name } else { $null }
$summary.mainThisPC = [bool]($main.FindAll($Scope::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button))) |
    Where-Object { $_.Current.Name -like 'This PC, *' })
Start-Sleep -Seconds 1
Save-Screen 'main-hosts'
$inline = Wait-For { $found = Find-Item $main $InlineTask; if ($found) { Select-Item $found; $true } } 20
if (-not $inline) { Finish "no task named $InlineTask in the main window" }
if (-not (Wait-For { (Read-Events) -contains "inline remote: $hostName" } 20)) { Finish 'inline task not shown' }
$summary.inlineTask = [bool](Wait-For { (Read-Events) -contains "remote showing: $InlineTask" } 20)
$summary.inlineComposer = [bool](Wait-For { Find-Field $main } 10)
Start-Sleep -Seconds 1
$found = Find-Item $hostWindow $InlineTask
$summary.hostWindowKeptOwnSelection = [bool]$found -and -not (Test-Selected $found)
[void][RemoteDesktop]::BringForward($process.MainWindowHandle)
Start-Sleep -Seconds 1
Save-Screen 'main-inline-task'
$button = [System.Windows.Automation.ControlType]::Button
$panelButton = Wait-For { Find-Named $main 'Show side panel' $button } 10
if (-not $panelButton) { Finish 'no side panel button on the inline task' }
$panelButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
if (-not (Wait-For { (Read-Events) -contains 'side panel: new tab' } 10)) { Finish 'the inline task''s side panel did not open' }
$filesButton = Wait-For { Find-Named $main 'Files' $button } 10
$summary.inlineReviewButton = [bool](Find-Named $main 'Review' $button)
if (-not $filesButton) { Finish 'no Files in the inline task''s side panel' }
$filesButton.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
if (-not (Wait-For { (Read-Events) -contains 'side panel: files' } 10)) { Finish 'the inline task''s Files did not open' }
$summary.inlineFiles = "$(Wait-For { Read-Events | Where-Object { $_ -match '^files: \d+$' } | Select-Object -Last 1 } 30)"
Start-Sleep -Seconds 1
Save-Screen 'main-inline-files'
$closePanel = Wait-For { Find-Named $main 'Close panel' $button } 10
if ($closePanel) { $closePanel.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
$summary.inlineFilesClosed = [bool](Wait-For { (Read-Events) -contains 'side panel: closed' } 10)
$mainHome = Wait-For { $found = Find-Item $main 'Home'; if ($found) { Select-Item $found; $true } } 10
if ($mainHome) {
    $summary.newTaskHosts = [bool](Wait-For { $item = Find-Named $main 'Computer' ([System.Windows.Automation.ControlType]::Button)
        $item -and $item.Current.ItemStatus -eq 'This PC' } 10)
    Start-Sleep -Seconds 1
    Save-Screen 'main-new-task-hosts'
}

try {
    $hostWindow.GetCurrentPattern([System.Windows.Automation.TransformPattern]::Pattern).Move(0, 0)
} catch {
    $summary.hostWindowMoved = "$_"
}
[void][RemoteDesktop]::BringForward([IntPtr]$hostWindow.Current.NativeWindowHandle)
Save-Screen 'host'
for ($shown = 0; $shown -lt 6; $shown++) {
    $more = Find-Named $hostWindow 'Show more' ([System.Windows.Automation.ControlType]::Button)
    if (-not $more) { break }
    $more.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Start-Sleep -Milliseconds 500
}
$footer = Wait-For { $hostWindow.FindAll($Scope::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition($UIA::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button))) |
    Where-Object { $_.Current.Name -like "$hostName, *" } | Select-Object -First 1 } 10
$summary.footer = if ($footer) { $footer.Current.Name } else { $null }
if ($footer) {
    $footer.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $summary.footerMenu = [bool](Wait-For { Find-InApp "Remove$([char]0x2026)" ([System.Windows.Automation.ControlType]::MenuItem) } 5)
    Save-Screen 'host-menu'
    [void][RemoteDesktop]::BringForward([IntPtr]$hostWindow.Current.NativeWindowHandle)
    [RemoteDesktop]::Press(0x1B)
    Start-Sleep -Milliseconds 500
}

$item = Wait-For { $found = Find-Item $hostWindow $Task; if ($found) { Select-Item $found; $true } } 20
if (-not $item) { Finish "no task named $Task" }
if (-not (Wait-For { (Read-Events) -contains "remote showing: $Task" } 20)) { Finish 'task not shown' }
Start-Sleep -Seconds 2
Save-Screen 'task'
$summary.mainKeptOwnSelection = (Test-Selected (Find-Item $main 'Home')) -and -not (Test-Selected (Find-Item $main $Task))
$composer = Wait-For { Find-Field $hostWindow } 10
if (-not $composer) { Finish 'no composer' }
$composer.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Message)
[void][RemoteDesktop]::BringForward([IntPtr]$hostWindow.Current.NativeWindowHandle)
$composer.SetFocus()
[RemoteDesktop]::Press(0x0D)
if (-not (Wait-For { (Read-Events) -contains "remote sent: $Message" } 10)) {
    [void][RemoteDesktop]::BringForward([IntPtr]$hostWindow.Current.NativeWindowHandle)
    $composer.SetFocus()
    [RemoteDesktop]::Press(0x0D)
}
if (-not (Wait-For { (Read-Events) -contains "remote sent: $Message" } 10)) { Finish 'not sent' }
$summary.streamed = [bool](Wait-For { Read-Events | Where-Object { $_ -like 'remote answer streaming: Done.*' } } 40)
$summary.stopWhileStreaming = [bool](Find-Named $hostWindow 'Stop' ([System.Windows.Automation.ControlType]::Button))
Save-Screen 'streaming'
$answered = Wait-For { Read-Events | Where-Object { $_ -like 'remote answer: Done.*' } | Select-Object -Last 1 } 40
$summary.answer = "$answered"
$summary.answeredSeconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
if (-not $answered) { Finish 'no answer' }
Save-Screen 'answered'

$edit = Wait-For { Find-Named $hostWindow 'Edit message' ([System.Windows.Automation.ControlType]::Button) } 10
if ($edit) {
    $edit.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $summary.editStarted = [bool](Wait-For { Read-Events | Where-Object { $_ -like 'remote edit message: *' } } 10)
    Start-Sleep -Seconds 1
    Save-Screen 'edit-message'
    $cancelEdit = Wait-For { Find-Named $hostWindow 'Cancel edit' ([System.Windows.Automation.ControlType]::Button) } 10
    if ($cancelEdit) { $cancelEdit.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
    $summary.editCancelled = [bool](Wait-For { (Read-Events) -contains 'remote cancel edit' } 10)
} else {
    $summary.editStarted = 'no Edit message'
}

$cards = [ordered]@{ approval = 'Approve the index migration'; question = 'Pick the release name';
    failed = 'Regenerate the screenshots'; history = 'Summarize the crash reports'; limit = 'Write the migration guide';
    running = 'Build the release bundle' }
foreach ($card in $cards.GetEnumerator()) {
    $found = Wait-For { Find-Item $hostWindow $card.Value } 10
    if (-not $found) { $summary["card $($card.Key)"] = 'not listed'; continue }
    Select-Item $found
    $summary["card $($card.Key)"] = [bool](Wait-For { (Read-Events) -contains "remote showing: $($card.Value)" } 10)
    Start-Sleep -Seconds 2
    Save-Screen "card-$($card.Key)"
    if ($card.Key -eq 'limit') {
        $summary.limitActions = [bool](Find-Named $hostWindow 'Continue with another account' ([System.Windows.Automation.ControlType]::Button))
    }
}

$approval = 'Approve the index migration'
$found = Wait-For { Find-Item $hostWindow $approval } 10
if (-not $found) { Finish 'no approval task' }
Select-Item $found
[void](Wait-For { (Read-Events) -contains "remote showing: $approval" } 10)
$standing = Wait-For { Find-Named $hostWindow 'Always allow in this project (saved to .claude/settings.local.json)' ([System.Windows.Automation.ControlType]::SplitButton) } 10
if ($standing) {
    $standing.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $summary.standingAsked = [bool](Wait-For { Read-Events | Where-Object { $_ -like 'remote asks: *' } } 10)
    Start-Sleep -Seconds 1
    Save-Screen 'card-standing-asked'
    $cancel = Wait-For { Find-InApp 'Cancel' ([System.Windows.Automation.ControlType]::Button) } 10
    if ($cancel) {
        $cancel.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    } elseif ($summary.standingAsked) {
        $summary.cancelledWithEscape = $true
        [void][RemoteDesktop]::BringForward([IntPtr]$hostWindow.Current.NativeWindowHandle)
        [RemoteDesktop]::Press(0x1B)
    }
    Start-Sleep -Seconds 1
}
$allow = Wait-For { Find-Named $hostWindow 'Allow' ([System.Windows.Automation.ControlType]::Button) } 10
if (-not $allow) { Finish 'no Allow on the approval card' }
$allow.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
if (-not (Wait-For { (Read-Events) -contains 'remote answered: Allow' } 10)) { Finish 'not answered on the host' }
$summary.answeredOnHost = $true
$summary.standingSent = [bool]((Read-Events) | Where-Object { $_ -like 'remote answered: Always allow*' })
Start-Sleep -Seconds 3
Save-Screen 'card-approval-answered'

$homeItem = Wait-For { $found = Find-Item $hostWindow 'Home'; if ($found) { Select-Item $found; $true } } 10
if (-not $homeItem) { Finish 'no Home' }
if (-not (Wait-For { (Read-Events) -contains 'remote new task' } 10)) { Finish 'new task not shown' }
$ready = Wait-For { Read-Events | Where-Object { $_ -like 'remote new task ready: *' } | Select-Object -Last 1 } 20
$summary.newTaskReady = "$ready"
if (-not $ready) { Finish 'new task not ready' }
Start-Sleep -Seconds 2
$summary.newTaskControls = (@('Harness', 'Model', 'Effort', 'Permissions', 'New worktree') | Where-Object {
    Find-Named $hostWindow $_ ([System.Windows.Automation.ControlType]::Button) -or
    Find-Named $hostWindow $_ ([System.Windows.Automation.ControlType]::CheckBox) }) -join ', '
Save-Screen 'new-task'
$field = Wait-For { Find-Field $hostWindow } 10
if (-not $field) { Finish 'no new task composer' }
$field.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($NewTask)
$start = Wait-For { $found = Find-Named $hostWindow 'Start task' ([System.Windows.Automation.ControlType]::Button)
    if ($found -and $found.Current.IsEnabled) { $found } } 10
if (-not $start) { Finish 'Start task not enabled' }
Save-Screen 'new-task-typed'
$start.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
if (-not (Wait-For { (Read-Events) -contains "remote new task start: $NewTask" } 10)) { Finish 'new task not started' }
if (-not (Wait-For { (Read-Events) -contains "remote showing: $NewTask" } 30)) { Finish 'started task not shown' }
$summary.newTaskStarted = $true
$summary.newTaskAnswered = [bool](Wait-For { $events = @(Read-Events)
    $at = [array]::LastIndexOf($events, "remote showing: $NewTask")
    $at -ge 0 -and @($events | Select-Object -Skip ($at + 1) | Where-Object { $_ -like 'remote answer: *' }).Count -gt 0 } 30)
$summary.newTaskRowChosen = [bool](Wait-For { $item = Find-Item $hostWindow $NewTask
    $item -and $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Current.IsSelected } 10)
Start-Sleep -Seconds 2
Save-Screen 'new-task-started'

[void][RemoteDesktop]::BringForward($process.MainWindowHandle)
$removeName = "Remove $hostName"
$remove = $null
$tries = 0
$deadline = (Get-Date).AddSeconds(30)
while (-not $remove -and (Get-Date) -lt $deadline) {
    $tries += 1
    [void](Wait-For { $found = Find-Named $main 'Settings' ([System.Windows.Automation.ControlType]::Button)
        if ($found) { Select-Item $found; $true } } 10)
    [void](Wait-For { Select-Section $main 'Remote' } 5)
    $remove = Wait-For { Find-Named $main $removeName ([System.Windows.Automation.ControlType]::Button) } 4
}
if (-not $remove) { Finish 'no Remove button' }
Save-Screen 'paired'
$remove.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
$confirm = Wait-For { Find-InApp 'Remove' ([System.Windows.Automation.ControlType]::Button) } 10
Save-Screen 'remove-asked'
if ($confirm) {
    $confirm.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
} else {
    $summary.removedWithEnter = $true
    [void][RemoteDesktop]::BringForward($process.MainWindowHandle)
    [RemoteDesktop]::Press(0x0D)
}
if (-not (Wait-For { (Read-Events) -contains "remote host removed: $hostName" } 10)) { Finish 'not removed' }
$closed = Wait-For { -not $UIA::RootElement.FindFirst($Scope::Children, (New-Object System.Windows.Automation.AndCondition(@(
    (New-Object System.Windows.Automation.PropertyCondition($UIA::ProcessIdProperty, $process.Id)),
    (New-Object System.Windows.Automation.PropertyCondition($UIA::NameProperty, $hostName)))))) } 10
if (-not $closed) { Finish 'host window still open' }
if (-not (Wait-For { -not (Find-Named $main $removeName ([System.Windows.Automation.ControlType]::Button)) } 15)) { Finish 'host still listed' }
$summary.connectChosen = [bool](Wait-For { $item = Find-Named $main 'Settings' ([System.Windows.Automation.ControlType]::Button)
    $item -and $item.Current.ItemStatus -eq 'Selected' } 10)
if (-not $summary.connectChosen) { Finish 'Settings no longer chosen' }
$summary.removed = $true
Save-Screen 'removed'
Finish 'answered'
