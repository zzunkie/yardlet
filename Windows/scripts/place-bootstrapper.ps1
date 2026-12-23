param([Parameter(Mandatory)] [string] $Binaries)
$ErrorActionPreference = 'Stop'

$generated = Join-Path (Split-Path $PSScriptRoot -Parent) 'Bindings\Generated\CWindowsAppSDK'
foreach ($name in 'Microsoft.WindowsAppRuntime.Bootstrap.dll', 'Microsoft.Web.WebView2.Core.dll') {
    $dll = Join-Path $generated "bin\$name"
    Copy-Item $dll $Binaries
    $signature = Get-AuthenticodeSignature (Join-Path $Binaries $name)
    Write-Output "$dll, signed by $($signature.SignerCertificate.Subject) ($($signature.Status))"
}

$runtime = (New-Item -ItemType Directory -Force (Join-Path $Binaries 'WindowsAppRuntime')).FullName
Copy-Item (Join-Path $generated 'runtime\*') $runtime
if (-not (Test-Path (Join-Path $runtime 'MSIX.identities'))) { throw "No MSIX.identities among the runtime's packages" }
Get-ChildItem $runtime | ForEach-Object { "WindowsAppRuntime\$($_.Name), $([math]::Round($_.Length / 1MB, 1)) MB" }
