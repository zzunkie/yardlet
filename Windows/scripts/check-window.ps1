param(
    [Parameter(Mandatory)] [string] $Executable,
    [Parameter(Mandatory)] [string] $Name,
    [Parameter(Mandatory)] [string] $OutDirectory,
    [version] $MinimumRuntime
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
New-Item -ItemType Directory -Force $OutDirectory | Out-Null
$OutDirectory = (Resolve-Path $OutDirectory).Path

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
. (Join-Path $PSScriptRoot 'tray.ps1')
Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Threading;
public static class Desktop {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int x, int y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr LoadKeyboardLayout(string id, uint flags);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] public static extern IntPtr GetKeyboardLayout(uint thread);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint type);
    [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }

    public static void Press(byte key) {
        byte scan = (byte)MapVirtualKey(key, 0);
        keybd_event(key, scan, 0, UIntPtr.Zero);
        Thread.Sleep(40);
        keybd_event(key, scan, 2, UIntPtr.Zero);
        Thread.Sleep(120);
    }

    public static void Click(int x, int y) {
        SetCursorPos(x, y);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero);
        mouse_event(4, 0, 0, 0, UIntPtr.Zero);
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
        if (& $condition) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

$summary = [ordered]@{ name = $Name }

$languages = Get-WinUserLanguageList
if (-not ($languages | Where-Object { $_.LanguageTag -like 'ko*' })) {
    $languages.Add('ko-KR')
    Set-WinUserLanguageList $languages -Force
}
$summary.languages = ((Get-WinUserLanguageList) | ForEach-Object { "$($_.LanguageTag) [$($_.InputMethodTips -join ', ')]" }) -join '; '

$dumps = Join-Path $env:RUNNER_TEMP "$Name-dumps"
$dumpKey = "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\$(Split-Path $Executable -Leaf)"
New-Item -Force $dumpKey | Out-Null
Set-ItemProperty $dumpKey DumpFolder $dumps
Set-ItemProperty $dumpKey DumpType 2

$zoneBefore = (Get-TimeZone).Id
Set-TimeZone -Id 'Korea Standard Time'

$eventLog = Join-Path $OutDirectory "$Name-events.log"
$env:YARDLET_QA_EVENT_LOG = $eventLog
$env:YARDLET_QA_LOG_CONTENTS = '1'
$started = Get-Date
$standardError = Join-Path $OutDirectory "$Name-stderr.txt"
$process = Start-Process -FilePath $Executable -WorkingDirectory (Split-Path $Executable) -PassThru `
    -RedirectStandardError $standardError -RedirectStandardOutput (Join-Path $OutDirectory "$Name-stdout.txt")
$null = $process.Handle
$shown = Wait-For { $process.Refresh(); $process.HasExited -or $process.MainWindowHandle -ne [IntPtr]::Zero } 90
if ($process.HasExited -or -not $shown) {
    $summary.result = if ($process.HasExited) { "exited with $($process.ExitCode) before showing a window" } else { 'no window within 90 seconds' }
    $summary.events = (Read-Events) -join ' | '
    if (Test-Path $standardError) { $summary.standardError = (Get-Content $standardError -Tail 20) -join "`n" }
    $summary.eventViewer = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $started } -ErrorAction SilentlyContinue |
        Select-Object -First 6 | ForEach-Object { "$($_.ProviderName): $($_.Message)" }) -join "`n----`n"
    Save-Screen 'no-window'
    Start-Sleep -Seconds 10
    $dump = Get-ChildItem $dumps -Filter *.dmp -ErrorAction SilentlyContinue | Select-Object -First 1
    $debugger = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($dump -and $debugger) {
        $analysis = & $debugger.FullName -z $dump.FullName -c '.symfix; .reload; !analyze -v; q' 2>&1
        $analysis | Set-Content (Join-Path $OutDirectory "$Name-crash.txt") -Encoding UTF8
        $summary.crash = @($analysis | Where-Object { $_ -match 'STOWED|HRESULT|ERROR_CODE|EXCEPTION_CODE_STR|SYMBOL_NAME|FAILURE_BUCKET|Error|Message|Text' } | Select-Object -First 40) -join "`n"
    } else {
        $summary.crash = "dump: $([bool] $dump), debugger: $([bool] $debugger)"
    }
    $summary | ConvertTo-Json | Set-Content (Join-Path $OutDirectory "$Name-summary.json") -Encoding UTF8
    $summary | ConvertTo-Json
    exit 1
}
$summary.windowSeconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)
$ready = Wait-For { (Read-Events) -contains 'ready' } 30
$summary.ready = $ready
$summary.readySeconds = [math]::Round(((Get-Date) - $started).TotalSeconds, 1)

Start-Sleep -Seconds 8
$process.Refresh()
$summary.workingSetMB = [math]::Round($process.WorkingSet64 / 1MB, 1)
$summary.privateMB = [math]::Round($process.PrivateMemorySize64 / 1MB, 1)
$summary.peakWorkingSetMB = [math]::Round($process.PeakWorkingSet64 / 1MB, 1)
$busy = $process.TotalProcessorTime
Start-Sleep -Seconds 5
$process.Refresh()
$summary.idleCpuMsIn5s = [math]::Round(($process.TotalProcessorTime - $busy).TotalMilliseconds)

$appDirectory = Split-Path $Executable
$groups = [ordered]@{ app = 0L; swiftRuntime = 0L; dotnetRuntime = 0L; windowsAppRuntime = 0L; system = 0L }
$counts = [ordered]@{ app = 0; swiftRuntime = 0; dotnetRuntime = 0; windowsAppRuntime = 0; system = 0 }
$loaded = @()
foreach ($file in ($process.Modules | ForEach-Object { $_.FileName } | Sort-Object -Unique)) {
    $group = if ($file.StartsWith($appDirectory, [StringComparison]::OrdinalIgnoreCase)) { 'app' }
        elseif ($file -match '\\Swift\\') { 'swiftRuntime' }
        elseif ($file -match '\\dotnet\\') { 'dotnetRuntime' }
        elseif ($file -match 'WindowsAppRuntime|\\WindowsApps\\') { 'windowsAppRuntime' }
        else { 'system' }
    $groups[$group] += (Get-Item $file).Length
    $counts[$group] += 1
    if ($group -ne 'system') { $loaded += "$group $([math]::Round((Get-Item $file).Length / 1KB)) KB $file" }
}
foreach ($group in @($groups.Keys)) {
    $summary["loaded_${group}_MB"] = [math]::Round($groups[$group] / 1MB, 1)
    $summary["loaded_${group}_files"] = $counts[$group]
}
$loaded | Set-Content (Join-Path $OutDirectory "$Name-modules.txt") -Encoding UTF8

if ($MinimumRuntime) {
    $xaml = $process.Modules | Where-Object ModuleName -eq 'Microsoft.UI.Xaml.dll'
    $summary.xamlPath = $xaml.FileName
    $framework = Get-AppxPackage -Name "Microsoft.WindowsAppRuntime.$($MinimumRuntime.Major)" |
        Where-Object { $_.Architecture -eq 'X64' -and (Join-Path $_.InstallLocation 'Microsoft.UI.Xaml.dll') -eq $xaml.FileName }
    $summary.frameworkVersion = $framework.Version
}

$window = $process.MainWindowHandle
$summary.foreground = [Desktop]::BringForward($window)
[void][Desktop]::SetWindowPos($window, [IntPtr]::Zero, 0, 0, 0, 0, 0x0001 -bor 0x0004)
Start-Sleep -Milliseconds 500
Save-Screen 'window'

try {
    $automation = [System.Windows.Automation.AutomationElement]::FromHandle($window)
    $listItem = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)
    $sessionItems = @($automation.FindAll([System.Windows.Automation.TreeScope]::Descendants, $listItem) |
        Where-Object { $_.Current.Name -ne 'Home' })
    $summary.sidebarItems = $sessionItems.Count
    $summary.sidebarNames = @($sessionItems | ForEach-Object { $_.Current.Name }) -join ' / '
    $summary.sidebarUnnamed = @($sessionItems | Where-Object { $_.Current.Name -in @('NavigationViewItem', 'ListViewItem', '') }).Count
    if ($sessionItems.Count -ge 2) {
        $sessionItems[1].GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        Start-Sleep -Seconds 1
    }
} catch {
    $summary.sidebarError = "$_"
}
$summary.showing = @(Read-Events | Where-Object { $_ -like 'showing: *' }) -join ' / '
Save-Screen 'selected'

function Find-Composer {
    [System.Windows.Automation.AutomationElement]::FromHandle($window).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.AndCondition(
            (New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)),
            (New-Object System.Windows.Automation.NotCondition((New-Object System.Windows.Automation.PropertyCondition(
                [System.Windows.Automation.AutomationElement]::NameProperty, 'Search tasks')))))))
}

$processId = 0
$thread = [Desktop]::GetWindowThreadProcessId($window, [ref] $processId)
$korean = [Desktop]::LoadKeyboardLayout('00000412', 1)
for ($attempt = 1; $attempt -le 2; $attempt++) {
    if ($attempt -gt 1) { [void][Desktop]::BringForward($window) }
    # The composer's text; its row of buttons stands below it.
    $box = try { (Find-Composer).Current.BoundingRectangle } catch { $null }
    if ($box -and $box.Width -gt 0 -and $box.Height -gt 0) {
        [Desktop]::Click([int]($box.Left + $box.Width / 2), [int]($box.Top + $box.Height / 2))
    } else {
        $rect = New-Object Desktop+Rect
        [void][Desktop]::GetWindowRect($window, [ref] $rect)
        [Desktop]::Click([int](($rect.Left + 260 + $rect.Right) / 2), $rect.Bottom - 50)
    }
    Start-Sleep -Milliseconds 500
    [void][Desktop]::PostMessage($window, 0x0050, [IntPtr]::Zero, $korean)
    Start-Sleep -Seconds 1
    $summary.keyboardLayout = '{0:X8}' -f ([Desktop]::GetKeyboardLayout($thread).ToInt64() -band 0xFFFFFFFF)
    [Desktop]::Press(0x15)
    foreach ($key in 0x47, 0x4B, 0x53, 0x52, 0x4D, 0x46) { [Desktop]::Press([byte] $key) }
    Start-Sleep -Milliseconds 800
    Save-Screen 'composing'
    [Desktop]::Press(0x0D)
    Start-Sleep -Seconds 2
    Save-Screen 'sent'
    $summary.typingAttempts = $attempt
    if (@(Read-Events | Where-Object { $_ -like 'composition*' }).Count -gt 0) { break }
}

$expected = [string]::new([char[]] @([char] 0xD55C, [char] 0xAE00))
$events = Read-Events
$sent = @($events | Where-Object { $_ -like 'sent: *' } | ForEach-Object { $_.Substring(6) })
$summary.sent = $sent -join ' | '
$summary.sentCodePoints = ($sent | ForEach-Object { ($_.ToCharArray() | ForEach-Object { 'U+{0:X4}' -f [int] $_ }) -join ' ' }) -join ' | '
$summary.tasks = @($events | Where-Object { $_ -like 'tasks:*' }) -join ' / '
$summary.compositionEvents = @($events | Where-Object { $_ -like 'composition*' }).Count
$summary.korean = if ($sent -contains $expected) { 'sent as typed' } elseif ($sent.Count) { 'sent, but not as typed' } else { 'nothing sent' }

try {
    $automation = [System.Windows.Automation.AutomationElement]::FromHandle($window)
    $type = [System.Windows.Automation.AutomationElement]::ControlTypeProperty
    $edit = Find-Composer
    $send = $automation.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition($type, [System.Windows.Automation.ControlType]::Button)),
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Send')))))
    $summary.sendButton = [bool]$send
    $value = $edit.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
    $value.SetValue('first line')
    $edit.SetFocus()
    $sentBefore = @(Read-Events | Where-Object { $_ -like 'sent: *' }).Count
    [Desktop]::keybd_event(0x10, 0, 0, [UIntPtr]::Zero)
    [Desktop]::Press(0x0D)
    [Desktop]::keybd_event(0x10, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Seconds 1
    $summary.shiftEnter = if ($value.Current.Value -match "[`r`n]") { 'new line' } else { "no new line: $($value.Current.Value)" }
    $summary.shiftEnterSent = @(Read-Events | Where-Object { $_ -like 'sent: *' }).Count - $sentBefore
    Save-Screen 'new-line'
    $value.SetValue('')
} catch {
    $summary.shiftEnterError = "$_"
}
function Find-Exact($root, [string] $text, $type) {
    $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $text)),
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $type)))))
}

function Find-Starting([string] $text, $type) {
    @($automation.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $type)))) |
        Where-Object { try { $_.Current.Name.StartsWith($text) } catch { $false } } | Select-Object -First 1
}

function Select-Exact($root, [string] $text) {
    $item = Find-Exact $root $text ([System.Windows.Automation.ControlType]::ListItem)
    if (-not $item) { return $false }
    $item.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    return $true
}

function Invoke-Exact($root, [string] $text, $type) {
    $element = Find-Exact $root $text $type
    if (-not $element) { return $false }
    if ($element.GetSupportedPatterns() -contains [System.Windows.Automation.TogglePattern]::Pattern) {
        $element.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Toggle()
    } else {
        $element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    return $true
}

function Invoke-AccountMenu([string] $text) {
    $account = @($automation.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $button))) |
        Where-Object { $_.Current.Name -like 'Account menu, *' }) | Select-Object -First 1
    if (-not $account) { return $false }
    $account.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    Wait-For { Invoke-Exact $automation $text $menuItem } 5
}

function Seen([string] $line) { @(Read-Events | Where-Object { $_ -eq $line }).Count -gt 0 }

$button = [System.Windows.Automation.ControlType]::Button
$menuItem = [System.Windows.Automation.ControlType]::MenuItem
$sections = @()
try {
    $automation = [System.Windows.Automation.AutomationElement]::FromHandle($window)
    [void][Desktop]::BringForward($window)
    $archivedBefore = @(Read-Events | Where-Object { $_ -like 'archived: *' }).Count
    [Desktop]::keybd_event(0x11, 0, 0, [UIntPtr]::Zero)
    [Desktop]::keybd_event(0x10, 0, 0, [UIntPtr]::Zero)
    [Desktop]::Press(0x41)
    [Desktop]::keybd_event(0x10, 0, 2, [UIntPtr]::Zero)
    [Desktop]::keybd_event(0x11, 0, 2, [UIntPtr]::Zero)
    $archivedTitle = $null
    # A task that is still working asks first, in a dialog whose button of agreement has this ID.
    $agreement = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'PrimaryButton')),
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Archive')))
    $isArchived = { @(Read-Events | Where-Object { $_ -like 'archived: *' }).Count -gt $archivedBefore }
    [void](Wait-For { (& $isArchived) -or $automation.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $agreement) } 5)
    $agree = $automation.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $agreement)
    if ($agree) {
        $summary.archiveQuestion = 'asked'
        Start-Sleep -Milliseconds 800
        Save-Screen 'archive-question'
        $agree.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        if (-not (Wait-For $isArchived 10)) { throw 'the question about archiving was answered, but nothing was archived' }
    }
    if (& $isArchived) {
        $archivedTitle = (Read-Events | Where-Object { $_ -like 'archived: *' } | Select-Object -Last 1).Substring(10)
    }
    $summary.archivedTask = "$archivedTitle"
    if (-not (Wait-For { Invoke-AccountMenu 'Archived tasks' } 15)) { throw 'no Archived tasks item' }
    if (-not (Wait-For { Seen 'showing archived tasks' } 10)) { throw 'archived tasks not shown' }
    [void](Wait-For { Read-Events | Where-Object { $_ -like 'archived tasks: *' } } 15)
    $summary.archivedTasks = "$(Read-Events | Where-Object { $_ -like 'archived tasks: *' } | Select-Object -Last 1)"
    Start-Sleep -Milliseconds 800
    Save-Screen 'archived'
    if ($archivedTitle) {
        $opened = Wait-For { $row = Find-Starting "$archivedTitle, " $button
            if ($row) { $row.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); $true } } 10
        if (-not $opened) { throw "no archived row for $archivedTitle" }
        if (-not (Wait-For { Seen 'archived task shown' } 10)) { throw 'the archived task was not shown' }
        if (-not (Wait-For { try { (Find-Starting "$archivedTitle, " $button).Current.ItemStatus -eq 'Selected' } catch { $false } } 10)) {
            throw 'another archived task was shown'
        }
        Start-Sleep -Seconds 2
        Save-Screen 'archived-preview'
        # The row in the list has a button of the same name; the one below the conversation, further right, also opens the task.
        $restored = Wait-For { $found = @($automation.FindAll([System.Windows.Automation.TreeScope]::Descendants,
                (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, "Unarchive $archivedTitle")))) |
                Sort-Object { $_.Current.BoundingRectangle.Left } | Select-Object -Last 1
            if ($found) { $found.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke(); $true } } 10
        if (-not $restored) { throw 'no Unarchive button' }
        if (-not (Wait-For { Seen 'unarchived' } 20)) { throw 'the task was not unarchived' }
        if (-not (Wait-For { Find-Starting "$archivedTitle, " ([System.Windows.Automation.ControlType]::ListItem) } 10)) { throw 'the unarchived task is not in the sidebar' }
        $summary.archiveRoundTrip = 'restored'
        Start-Sleep -Seconds 1
        Save-Screen 'unarchived'
    }

    # Archived tasks stand in the sidebar's place, its foot with Settings included.
    if (Find-Exact $automation 'Back to tasks' $button) {
        [void](Wait-For { Invoke-Exact $automation 'Back to tasks' $button } 5)
        $summary.backToTasks = [bool](Wait-For { -not (Find-Exact $automation 'Back to tasks' $button) } 5)
    }
    if (-not (Wait-For { Invoke-Exact $automation 'Settings' $button } 10)) { throw 'no Settings item' }
    if (-not (Wait-For { Seen 'showing settings' } 10)) { throw 'settings not shown' }
    foreach ($section in @(@('General', 'general'), @('Appearance', 'appearance'), @('Harness Accounts', 'accounts'), @('Remote', 'remote'))) {
        if (-not (Wait-For { Select-Exact $automation $section[0] } 10)) { throw "no $($section[0]) section" }
        if (-not (Wait-For { Seen "settings section: $($section[1])" } 10)) { throw "$($section[0]) not shown" }
        Start-Sleep -Milliseconds 1200
        Save-Screen "settings-$($section[1])"
        $sections += $section[1]
        if ($section[1] -eq 'appearance') {
            if ((Wait-For { Invoke-Exact $automation 'Dark' $button } 10) -and (Wait-For { Seen 'theme preference: dark' } 10)) {
                Start-Sleep -Milliseconds 1200
                Save-Screen 'settings-appearance-dark'
                $summary.darkTheme = if (Seen 'theme: dark') { 'dark' } else { 'not applied' }
                [void](Wait-For { Invoke-Exact $automation 'System' $button } 10)
                [void](Wait-For { Seen 'theme preference: system' } 10)
                Start-Sleep -Milliseconds 800
            } else {
                $summary.darkTheme = 'not chosen'
            }
        }
    }
} catch {
    $summary.settingsError = "$_"
    Save-Screen 'settings-error'
}
$summary.settingsSections = $sections -join ', '
$summary.yardletAccount = "$(Read-Events | Where-Object { $_ -like 'yardlet account: *' } | Select-Object -Last 1)"
$summary.links = "$(Read-Events | Where-Object { $_ -like 'links: *' } | Select-Object -First 2)"

$summary.result = 'window shown'
if ($summary.settingsError) { $summary.result = "settings and archived tasks: $($summary.settingsError)" }
if ($summary.darkTheme -eq 'not applied') { $summary.result = "dark theme: $($summary.darkTheme)" }
$summary.timeZone = "$(Read-Events | Where-Object { $_ -like 'time zone: *' } | Select-Object -First 1)"
if ($summary.timeZone -ne 'time zone: Asia/Seoul') { $summary.result = "the app read another time zone: $($summary.timeZone)" }
if ($summary.sidebarUnnamed) { $summary.result = "$($summary.sidebarUnnamed) task rows named for their type" }

$process.Refresh()
$summary.workingSetAfterTypingMB = [math]::Round($process.WorkingSet64 / 1MB, 1)
$mainWindow = $process.MainWindowHandle
$tray = [YardletTray]::Window($process.Id)
$summary.trayIcon = if ($tray -eq [IntPtr]::Zero) { 'no tray window' } elseif ([YardletTray]::HasIcon($tray)) { 'shown' } else { 'not shown' }
[void]$process.CloseMainWindow()
$hidden = Wait-For { $process.HasExited -or (-not [YardletTray]::IsWindowVisible($mainWindow) -and (Read-Events) -contains 'window: hidden to tray') } 10
$summary.closeToTray = if ($process.HasExited) { 'quit' } elseif ($hidden) { 'hidden' } else { 'still shown' }
if ($summary.closeToTray -eq 'hidden') {
    [void][YardletTray]::Click($tray)
    $summary.trayRestore = if (Wait-For { [YardletTray]::IsWindowVisible($mainWindow) } 10) { 'shown' } else { 'still hidden' }
    Save-Screen 'restored-from-tray'
    [void][YardletTray]::Quit($tray)
}
if (-not $process.WaitForExit(10000)) {
    $process.Kill()
    $summary.result = 'the app did not quit from the tray in time'
} elseif ($process.ExitCode -ne 0) {
    $summary.result = "the app exited with $($process.ExitCode)"
}
if ($summary.result -eq 'window shown' -and ($summary.trayIcon -ne 'shown' -or $summary.closeToTray -ne 'hidden' -or $summary.trayRestore -ne 'shown')) {
    $summary.result = "tray: icon $($summary.trayIcon), close $($summary.closeToTray), restore $($summary.trayRestore)"
}
if (-not $ready) { $summary.result = 'the app did not become ready' }
if ($MinimumRuntime -and (-not $framework -or [version]$framework.Version -lt $MinimumRuntime)) {
    $summary.result = "expected XAML from runtime $MinimumRuntime or later, loaded $($summary.xamlPath)"
}
Set-TimeZone -Id $zoneBefore

$summary | ConvertTo-Json | Set-Content (Join-Path $OutDirectory "$Name-summary.json") -Encoding UTF8
$summary | ConvertTo-Json
if ($summary.result -ne 'window shown') { exit 1 }
