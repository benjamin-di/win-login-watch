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
    [string]$WebhookFormat = 'json',
    [string]$McpEmailUrl = '',
    [string]$McpEmailToken = '',
    [string[]]$McpEmailTo = @(),
    [string]$McpEmailToolName = 'outlook_send_with_attachments',
    [string]$McpEmailHeaderName = '',
    [string]$McpEmailHeaderValue = '',
    [switch]$DisableMcpEmail,
    [string]$SmtpHost = '',
    [int]$SmtpPort = 587,
    [string]$SmtpUsername = '',
    [string]$SmtpSecret = '',
    [string]$SmtpFrom = '',
    [string[]]$SmtpTo = @()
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
if ($McpEmailUrl -or $McpEmailToken -or $McpEmailTo.Count -gt 0) {
    if (-not $cfg.alerts.PSObject.Properties['mcpEmail']) {
        $cfg.alerts | Add-Member -NotePropertyName 'mcpEmail' -NotePropertyValue ([pscustomobject]@{
            enabled     = $false
            url         = ''
            toolName    = 'send_with_attachments'
            to          = @()
            headers     = [pscustomobject]@{}
            attachPhoto = $true
        })
    }
    if ($McpEmailUrl) {
        if ($McpEmailUrl -match '[<>]') {
            throw "McpEmailUrl contains placeholder characters ('$McpEmailUrl'). Pass your actual HTTPS /mcp endpoint URL."
        }
        $cfg.alerts.mcpEmail.url = $McpEmailUrl
        $cfg.alerts.mcpEmail.enabled = $true
    }
    if ($McpEmailToken) {
        if ($McpEmailToken -match '^<.*>$') {
            throw 'McpEmailToken looks like a placeholder. Pass your actual bearer token.'
        }
        $secretMap['mcpEmailToken'] = $McpEmailToken
    }
    if ($McpEmailTo.Count -gt 0) {
        $cfg.alerts.mcpEmail.to = @($McpEmailTo)
    }
    if ($McpEmailToolName) {
        $cfg.alerts.mcpEmail.toolName = $McpEmailToolName
    }
    if ($McpEmailHeaderName -and $McpEmailHeaderValue) {
        if (-not $cfg.alerts.mcpEmail.headers) {
            $cfg.alerts.mcpEmail.headers = [pscustomobject]@{}
        }
        $cfg.alerts.mcpEmail.headers | Add-Member -NotePropertyName $McpEmailHeaderName -NotePropertyValue $McpEmailHeaderValue -Force
    }
}
if ($DisableMcpEmail -and $cfg.alerts.PSObject.Properties['mcpEmail']) {
    $cfg.alerts.mcpEmail.enabled = $false
}
if ($SmtpHost -or $SmtpUsername -or $SmtpSecret -or $SmtpTo.Count -gt 0) {
    if (-not $cfg.alerts.PSObject.Properties['smtp']) {
        $cfg.alerts | Add-Member -NotePropertyName 'smtp' -NotePropertyValue ([pscustomobject]@{
            enabled     = $false
            host        = 'smtp.gmail.com'
            port        = 587
            useStartTls = $true
            username    = ''
            from        = ''
            to          = @()
            attachPhoto = $true
        })
    }
    if ($SmtpHost) { $cfg.alerts.smtp.host = $SmtpHost }
    if ($SmtpPort) { $cfg.alerts.smtp.port = $SmtpPort }
    if ($SmtpUsername) { $cfg.alerts.smtp.username = $SmtpUsername }
    if ($SmtpFrom) {
        $cfg.alerts.smtp.from = $SmtpFrom
    } elseif ($SmtpUsername -and -not $cfg.alerts.smtp.from) {
        $cfg.alerts.smtp.from = $SmtpUsername
    }
    if ($SmtpTo.Count -gt 0) { $cfg.alerts.smtp.to = @($SmtpTo) }
    if ($SmtpSecret) {
        if ($SmtpSecret -match '^<.*>$') {
            throw 'SmtpSecret looks like a placeholder. Pass your actual SMTP password / app password.'
        }
        $secretMap['smtpPassword'] = $SmtpSecret
    }
    $cfg.alerts.smtp.enabled = $true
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
