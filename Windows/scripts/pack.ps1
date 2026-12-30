param(
    [Parameter(Mandatory)] [string] $Binaries,
    [Parameter(Mandatory)] [string] $OutDirectory,
    [string] $Version,
    [string] $UpdateFeed,
    [switch] $Release,
    [string] $SignParameters = $env:YARDLET_WINDOWS_SIGN_PARAMETERS,
    [string] $SignTemplate = $env:YARDLET_WINDOWS_SIGN_TEMPLATE
)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
$work = Join-Path $root 'Windows/.work'
New-Item -ItemType Directory -Force $work | Out-Null

$plist = [xml](Get-Content (Join-Path $root 'Packaging/Info.plist') -Raw)
$keys = $plist.plist.dict.ChildNodes
for ($i = 0; $i -lt $keys.Count; $i++) {
    if ($keys[$i].InnerText -eq 'CFBundleShortVersionString') { $ownVersion = $keys[$i + 1].InnerText; break }
}
if (-not $Version) { $Version = $ownVersion }
if (-not $Version) { throw 'No version given, and none in Packaging/Info.plist' }

# A release's own rules: what everyone installs updates itself, signs in to every service and reaches the
# relay, carries the version its commit names, and was built from the commit that is checked out here.
if ($Release) {
    if (-not $UpdateFeed) { $UpdateFeed = 'https://github.com/zzunkie/yardlet' }
    if ($Version -ne $ownVersion) { throw "A release has the version in Packaging/Info.plist, $ownVersion, not $Version" }
    if ((Test-Path $OutDirectory) -and (Get-ChildItem $OutDirectory -Force)) {
        throw "$OutDirectory isn't empty: with an older package in it the feed lists a delta too, which the release wouldn't carry"
    }
    $gathered = Join-Path $Binaries 'commit.txt'
    if (-not (Test-Path $gathered)) { throw "No commit.txt in $Binaries, which windows-app.yml writes into windows-app-bin" }
    $built = (Get-Content $gathered -TotalCount 1).Trim()
    $here = (git -C $root rev-parse HEAD).Trim()
    if ($built -ne $here) { throw "The app in $Binaries was built from $built, but $here is checked out here" }
    if (git -C $root status --porcelain --untracked-files=no) { throw 'This checkout has changes that are not committed' }
    "Release: $Version from $here"
}

$velopack = '1.2.161'
$libraryHash = '31de8f2cf05a47bd5328a9f98b0c41aec1582156f6075f1058b26941f7f17c20'
$tools = Join-Path $work "vpk-$velopack"
$vpk = Join-Path $tools 'vpk.exe'
if (-not (Test-Path $vpk)) {
    dotnet tool install vpk --version $velopack --tool-path $tools | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "dotnet tool install vpk ended with $LASTEXITCODE" }
}
$library = Join-Path $work "velopack_libc_$velopack"
if (-not (Test-Path (Join-Path $library 'lib'))) {
    $zip = Join-Path $work "velopack_libc_$velopack.zip"
    Invoke-WebRequest -Uri "https://github.com/velopack/velopack/releases/download/$velopack/velopack_libc_$velopack.zip" -OutFile $zip
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne $libraryHash) { throw "velopack_libc_$velopack.zip has SHA-256 $hash, not $libraryHash" }
    Expand-Archive $zip $library -Force
}

$stage = Join-Path $work 'pack'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory $stage | Out-Null
$main = 'NativeHarnessClient.exe'
$helper = 'yardlet-mcp.exe'
Copy-Item (Join-Path $Binaries $main), (Join-Path $Binaries $helper) $stage
Get-ChildItem $Binaries -File | Where-Object { $_.Extension -in '.dll', '.pri', '.winmd' } | Copy-Item -Destination $stage
Get-ChildItem $Binaries -Directory | Where-Object Name -match 'resources|bundle|^WindowsAppRuntime$' |
    Copy-Item -Destination $stage -Recurse
if (-not (Test-Path (Join-Path $stage 'Microsoft.WindowsAppRuntime.Bootstrap.dll')) -or
    -not (Test-Path (Join-Path $stage 'Microsoft.Web.WebView2.Core.dll')) -or
    -not (Test-Path (Join-Path $stage 'WindowsAppRuntime\MSIX.identities'))) {
    throw "No Windows App SDK bootstrapper, WebView2 library or runtime packages in $Binaries; run place-bootstrapper.ps1 first"
}
if (Test-Path (Join-Path $stage 'swiftCore.dll')) {
    'Swift runtime: the one beside the app'
} else {
    $runtime = Get-ChildItem "$env:LOCALAPPDATA\Programs\Swift\Runtimes\*\usr\bin" -Directory | Select-Object -First 1
    if (-not $runtime) { throw 'No Swift runtime beside the app or under %LOCALAPPDATA%\Programs\Swift\Runtimes' }
    Copy-Item "$runtime\*.dll" $stage
}
if ($env:YARDLET_RELAY_URL -or (Test-Path (Join-Path $root 'Packaging/RelayURL'))) {
    & (Join-Path $PSScriptRoot 'place-relay.ps1') -Destination $stage
} else {
    Get-ChildItem $Binaries -File | Where-Object Name -in 'YardletRelayURL', 'YardletRelayAlternateURL' | Copy-Item -Destination $stage
    if (Test-Path (Join-Path $stage 'YardletRelayURL')) { 'Relay: the one beside the app' } else { 'Relay: none built in' }
}
& (Join-Path $PSScriptRoot 'place-sign-ins.ps1') -Destination $stage
if ($Release) {
    $signIns = Get-Content (Join-Path $stage 'YardletSignIns.json') -Raw | ConvertFrom-Json
    $missing = @('GitHub', 'Google', 'Microsoft' | Where-Object { -not $signIns."Yardlet${_}OAuthClientID" })
    if ($missing) {
        throw "No sign-in for $($missing -join ' and '): put Packaging/GoogleOAuthClient.json and MicrosoftOAuthClient.json in this checkout"
    }
    if (-not (Test-Path (Join-Path $stage 'YardletRelayURL'))) { throw 'No relay beside the app: set YARDLET_RELAY_URL' }
}
Copy-Item (Join-Path $library 'lib/velopack_libc_win_x64_msvc.dll') $stage
Copy-Item (Join-Path $root 'LICENSE'), (Join-Path $root 'THIRD_PARTY_NOTICES.md') $stage
if ($Release) { Copy-Item $gathered $stage }
if ($UpdateFeed) {
    Set-Content -Path (Join-Path $stage 'YardletUpdateFeed') -Value $UpdateFeed -NoNewline -Encoding ascii
    'Updates: from the feed given'
} else {
    'Updates: none, no feed given'
}
$icon = Join-Path $stage 'Yardlet.ico'
& (Join-Path $PSScriptRoot 'set-app-icon.ps1') -Executable (Join-Path $stage $main) -Icon $icon -Version $Version
$executables = @(Get-ChildItem $stage -Recurse -File -Filter '*.exe' | ForEach-Object Name)
if (Compare-Object ($executables | Sort-Object) (@($main, $helper) | Sort-Object)) {
    throw "The app's folder has other executables than $main and ${helper}: $executables"
}
Get-ChildItem $stage -Recurse -File | Measure-Object -Property Length -Sum |
    ForEach-Object { "Packed: $($_.Count) files, $([math]::Round($_.Sum / 1MB, 1)) MB, version $Version" }

$arguments = @(
    'pack', '--packId', 'YardletApp', '--packVersion', $Version, '--packTitle', 'Yardlet', '--packAuthors', 'Yardlet',
    '--packDir', $stage, '--mainExe', $main, '--runtime', 'win11-x64', '--icon', $icon, '--shortcuts', 'StartMenuRoot',
    '--outputDir', $OutDirectory
)
if ($SignTemplate) {
    $arguments += @('--signTemplate', $SignTemplate)
    'Signing: with the template given'
} elseif ($SignParameters) {
    $arguments += @('--signParams', $SignParameters)
    "Signing: with signtool's arguments given"
} elseif ($Release) {
    Write-Warning 'Signing: none. Windows warns everyone who opens this installer'
} else {
    'Signing: none'
}
& $vpk @arguments
if ($LASTEXITCODE -ne 0) { throw "vpk pack ended with $LASTEXITCODE" }
Get-ChildItem $OutDirectory -File | ForEach-Object { "$($_.Name), $([math]::Round($_.Length / 1MB, 1)) MB" }
