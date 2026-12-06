param([Parameter(Mandatory)] [string] $Version)
$ErrorActionPreference = 'Stop'

$installer = Join-Path $env:RUNNER_TEMP 'swift.exe'
Invoke-WebRequest -Uri "https://download.swift.org/swift-$Version-release/windows10/swift-$Version-RELEASE/swift-$Version-RELEASE-windows10.exe" -OutFile $installer
$signature = Get-AuthenticodeSignature $installer
Write-Output "Signed by: $($signature.SignerCertificate.Subject)"
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Apple Inc\.') {
    throw "The installer's signature is $($signature.Status), by $($signature.SignerCertificate.Subject)"
}
$process = Start-Process -Wait -PassThru -FilePath $installer -ArgumentList '/quiet', '/norestart', '/log', (Join-Path $env:RUNNER_TEMP 'swift-install.log')
if ($process.ExitCode -ne 0) { throw "The installer ended with $($process.ExitCode)" }
foreach ($scope in 'Machine', 'User') {
    $path = [Environment]::GetEnvironmentVariable('Path', $scope)
    if ($path) { $path -split ';' | Where-Object { $_ -match 'Swift' } | Add-Content $env:GITHUB_PATH }
    $sdk = [Environment]::GetEnvironmentVariable('SDKROOT', $scope)
    if ($sdk) { "SDKROOT=$sdk" | Add-Content $env:GITHUB_ENV }
}

$clang = Get-Item "$env:LOCALAPPDATA\Programs\Swift\Toolchains\*\usr\bin\clang.exe" | Select-Object -First 1
if (-not $clang) { throw 'The toolchain has no clang.exe' }
'-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH' | Set-Content (Join-Path $clang.DirectoryName 'clang.cfg') -Encoding ascii
& $clang.FullName --version
