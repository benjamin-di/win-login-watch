#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$ConfigPath = 'C:\ProgramData\win-login-watch\config.json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
. (Join-Path $repoRoot 'src\Common.ps1')
. (Join-Path $repoRoot 'src\Send-Alert.ps1')

$cfg = Get-WatchConfig -ConfigPath $ConfigPath
$secretsPath = Join-Path $cfg.dataDir 'secrets.dpapi'
$secrets = Get-WatchSecret -SecretsPath $secretsPath

$latestPhoto = Get-ChildItem -Path (Join-Path $cfg.dataDir 'photos') -Filter '*.jpg' -Recurse -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1

$entry = [pscustomobject]@{
    timestamp      = [DateTimeOffset]::Now.ToString('o')
    computer       = $env:COMPUTERNAME
    channel        = 'Microsoft-Windows-HelloForBusiness/Operational'
    eventId        = 7001
    eventRecordId  = 0
    category       = 'failed_login'
    authMethod     = 'Windows Hello (Test)'
    username       = "$env:USERDOMAIN\$env:USERNAME"
    logonType      = 'Unlock'
    status         = '0xc000006d'
    subStatus      = '0xc0000380'
    reason         = 'Test alert from Test-Alert.ps1'
    sourceIp       = ''
    lockoutCounter = 0
    failureStreak  = 1
    wifiSsid       = (Get-CurrentWifiSsid)
    cameraStatus   = if ($latestPhoto) { 'captured' } else { '' }
    cameraName     = if ($latestPhoto) { 'Latest captured photo' } else { '' }
    photoPath      = if ($latestPhoto) { $latestPhoto.FullName } else { '' }
    cameraError    = ''
}

Write-Host "Sending test alert (photo: $($entry.photoPath))..." -ForegroundColor Cyan
Send-WatchAlert -Config $cfg -Secrets $secrets -Entry $entry

$alertLog = Join-Path $cfg.dataDir 'alerts.log'
if (Test-Path -LiteralPath $alertLog) {
    Write-Host "`nLatest alerts.log entries:" -ForegroundColor Cyan
    Get-Content -LiteralPath $alertLog -Tail 5
}
