param([Parameter(Mandatory)] [string] $Destination)
$ErrorActionPreference = 'Stop'
$packaging = Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'Packaging'

function Saved-Client([string] $name) {
    $path = Join-Path $packaging $name
    if (-not (Test-Path $path)) { return $null }
    $client = Get-Content $path -Raw | ConvertFrom-Json
    if ($client.PSObject.Properties['installed']) { return $client.installed }
    return $client
}

$ids = [ordered]@{}
$info = [xml] (Get-Content (Join-Path $packaging 'Info.plist') -Raw)
$key = $info.plist.dict.key | Where-Object { $_ -eq 'YardletGitHubOAuthClientID' }
if ($key) {
    $node = $info.SelectSingleNode("/plist/dict/key[text()='YardletGitHubOAuthClientID']/following-sibling::string[1]")
    $ids.YardletGitHubOAuthClientID = $node.InnerText.Trim()
}

$google = Saved-Client 'GoogleOAuthClient.json'
$googleID = if ($env:YARDLET_GOOGLE_CLIENT_ID) { $env:YARDLET_GOOGLE_CLIENT_ID } else { $google.client_id }
if ($googleID) {
    $secret = if ($env:YARDLET_GOOGLE_CLIENT_ID) { $env:YARDLET_GOOGLE_CLIENT_SECRET } else { $google.client_secret }
    $ids.YardletGoogleOAuthClientID = $googleID
    if ($secret) { $ids.YardletGoogleOAuthClientSecret = $secret }
}

$microsoft = Saved-Client 'MicrosoftOAuthClient.json'
$microsoftID = if ($env:YARDLET_MICROSOFT_CLIENT_ID) { $env:YARDLET_MICROSOFT_CLIENT_ID } else { $microsoft.client_id }
if ($microsoftID) { $ids.YardletMicrosoftOAuthClientID = $microsoftID }

$file = Join-Path $Destination 'YardletSignIns.json'
if ($ids.Count) {
    $ids | ConvertTo-Json | Set-Content -Path $file -NoNewline -Encoding ascii
} elseif (Test-Path $file) {
    Remove-Item $file
}
$names = @{ YardletGitHubOAuthClientID = 'GitHub'; YardletGoogleOAuthClientID = 'Google'; YardletMicrosoftOAuthClientID = 'Microsoft' }
$built = @($ids.Keys | Where-Object { $names[$_] } | ForEach-Object { $names[$_] })
if ($built) { "Sign-ins: $($built -join ', ')" } else { 'Sign-ins: none built in' }
