param(
    [Parameter(Mandatory)] [string] $Executable,
    [Parameter(Mandatory)] [string] $OutDirectory,
    [int] $Seconds = 150
)
# Opens pages of its own in the app's browser (WinUI/QABrowserCheck.swift), with the app's window off screen, and fails
# unless each thing the check tried went as it should.
$ErrorActionPreference = 'Stop'
$pages = Join-Path $OutDirectory 'browser'
if (Test-Path $pages) { Remove-Item $pages -Recurse -Force }
New-Item -ItemType Directory -Force $pages | Out-Null
$log = Join-Path (Resolve-Path $OutDirectory).Path 'browser-events.log'
Remove-Item $log -ErrorAction SilentlyContinue
$env:YARDLET_QA_EVENT_LOG = $log
$env:YARDLET_QA_BACKGROUND = '1'
$env:YARDLET_QA_BROWSER_CHECK = (Resolve-Path $pages).Path
$app = Start-Process $Executable -WorkingDirectory (Split-Path $Executable) -PassThru
$deadline = (Get-Date).AddSeconds($Seconds)
$done = $null
while (-not $done -and -not $app.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 500
    if (Test-Path $log) { $done = Get-Content $log -Encoding UTF8 | Where-Object { $_ -match '^browser check: (done|no )' } | Select-Object -First 1 }
}
$ended = $app.HasExited
if (-not $ended) { Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue }
$lines = @(if (Test-Path $log) { Get-Content $log -Encoding UTF8 | Where-Object { $_ -like 'browser*' } })
$lines
Remove-Item Env:YARDLET_QA_BROWSER_CHECK, Env:YARDLET_QA_BACKGROUND
if (-not $done) { throw "The browser check did not finish$(if ($ended) { ": the app ended with exit code $($app.ExitCode)" })" }
if ($done -ne 'browser check: done, 0 failed') { throw $done }
