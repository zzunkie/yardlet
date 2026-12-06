# Exercise the gathered app with the newest stable servicing release in its framework family.
# Build inputs and the MSIX files that ship stay pinned in projections.json.
param()
$ErrorActionPreference = 'Stop'

$packages = (Get-Content (Join-Path $PSScriptRoot '../Bindings/projections.json') -Raw | ConvertFrom-Json).packages
$floor = [version]($packages | Where-Object id -eq 'Microsoft.WindowsAppSDK.Runtime').version
$index = Invoke-RestMethod 'https://api.nuget.org/v3-flatcontainer/microsoft.windowsappsdk.runtime/index.json'
$latest = $index.versions | Where-Object { $_ -match '^\d+\.\d+\.\d+$' } |
    ForEach-Object { [version]$_ } | Where-Object { $_.Major -eq $floor.Major -and $_ -ge $floor } |
    Sort-Object -Descending | Select-Object -First 1
if (-not $latest) { throw "No stable Windows App Runtime at or above $floor in its major version" }
$minimum = [version]"$latest.0"
"WINDOWS_APP_RUNTIME_MINIMUM=$minimum" | Add-Content $env:GITHUB_ENV
$installed = Get-AppxPackage -Name "Microsoft.WindowsAppRuntime.$($floor.Major)" |
    Where-Object { $_.Architecture -eq 'X64' -and [version]$_.Version -ge $minimum }
if ($installed) {
    Write-Output "Testing the registered x64 framework at $($installed.Version -join ', ') (SDK $floor)"
    return
}
$url = "https://aka.ms/windowsappsdk/$($latest.Major).$($latest.Minor)/$latest/windowsappruntimeinstall-x64.exe"
$installer = Join-Path $env:RUNNER_TEMP 'windowsappruntimeinstall-x64.exe'
Invoke-WebRequest -Uri $url -OutFile $installer
$signature = Get-AuthenticodeSignature $installer
Write-Output "Signed by: $($signature.SignerCertificate.Subject)"
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
    throw "The installer's signature is $($signature.Status), by $($signature.SignerCertificate.Subject)"
}
$process = Start-Process -Wait -PassThru -FilePath $installer -ArgumentList '--quiet'
if ($process.ExitCode -ne 0) { throw "The installer ended with $($process.ExitCode)" }
Get-AppxPackage -Name 'Microsoft.WindowsAppRuntime*' | ForEach-Object { Write-Output "$($_.Name) $($_.Version)" }
