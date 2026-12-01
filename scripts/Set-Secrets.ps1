#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$DataDir = 'C:\ProgramData\win-login-watch',
    [string]$TelegramBotToken = '',
    [string]$TelegramChatId = '',
    [string]$WebhookUrl = '',
    [string]$WebhookBearerToken = '',
    [ValidateSet('json', 'text')]
    [string]$WebhookFormat = 'json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
. (Join-Path $repoRoot 'src\Common.ps1')

$configPath = Join-Path $DataDir 'config.json'
$secretsPath = Join-Path $DataDir 'secrets.dpapi'

if (-not (Test-Path -LiteralPath $configPath)) {
    throw "Run Install.ps1 first (missing $configPath)."
}

$cfg = Get-WatchConfig -ConfigPath $configPath
$secrets = Get-WatchSecret -SecretsPath $secretsPath

$secretMap = @{}
foreach ($p in $secrets.PSObject.Properties) {
    $secretMap[$p.Name] = $p.Value
}

if ($TelegramBotToken) {
    $secretMap['telegramBotToken'] = $TelegramBotToken
    $cfg.alerts.telegram.enabled = $true
}
if ($TelegramChatId) {
    $cfg.alerts.telegram.chatId = $TelegramChatId
}
if ($WebhookUrl) {
    $cfg.alerts.webhook.url = $WebhookUrl
    $cfg.alerts.webhook.format = $WebhookFormat
    $cfg.alerts.webhook.enabled = $true
}
if ($WebhookBearerToken) {
    $secretMap['webhookBearerToken'] = $WebhookBearerToken
}

$plainJson = ($secretMap | ConvertTo-Json -Compress)
$protected = Protect-WatchSecret -PlainText $plainJson
Set-Content -LiteralPath $secretsPath -Value $protected -Encoding UTF8

# Lock secrets.dpapi strictly to SYSTEM + Administrators
$acl = New-Object System.Security.AccessControl.FileSecurity
$acl.SetAccessRuleProtection($true, $false)
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'Allow')))
$acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'Allow')))
Set-Acl -LiteralPath $secretsPath -AclObject $acl

$cfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $configPath -Encoding UTF8

Write-Host "Updated encrypted secrets at $secretsPath and config at $configPath." -ForegroundColor Green
