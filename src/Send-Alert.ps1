#Requires -Version 5.1
Set-StrictMode -Version Latest

function Format-AlertMessage {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry
    )

    $icon = switch ($Entry.category) {
        'failed_login'  { '[ALERT] Failed Login' }
        'login_success' { '[INFO] Login / Unlock' }
        'lock'          { '[INFO] Locked' }
        default         { '[INFO] Event' }
    }

    $lines = @(
        "$icon on $($Entry.computer)"
        "Time: $($Entry.timestamp)"
        "User: $($Entry.username)"
        "Method: $($Entry.authMethod) (Event $($Entry.eventId))"
    )
    if ($Entry.reason) { $lines += "Reason: $($Entry.reason)" }
    if ($Entry.failureStreak -and $Entry.failureStreak -gt 1) {
        $lines += "Recent failures (5m): $($Entry.failureStreak)"
    }
    if ($null -ne $Entry.lockoutCounter -and $Entry.lockoutCounter -gt 0) {
        $lines += "Hello lockout counter: $($Entry.lockoutCounter)"
    }
    if ($Entry.wifiSsid) { $lines += "Wi-Fi: $($Entry.wifiSsid)" }
    if ($Entry.sourceIp) { $lines += "Source IP: $($Entry.sourceIp)" }
    if ($Entry.cameraStatus) { $lines += "Camera: $($Entry.cameraStatus)" }

    return ($lines -join "`n")
}

function Send-TelegramAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$BotToken,
        [Parameter(Mandatory = $true)]
        [string]$ChatId,
        [Parameter(Mandatory = $true)]
        [string]$Caption,
        [Parameter(Mandatory = $false)]
        [string]$PhotoPath = ''
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    if ($PhotoPath -and (Test-Path -LiteralPath $PhotoPath)) {
        $uri = "https://api.telegram.org/bot$BotToken/sendPhoto"
        $boundary = [System.Guid]::NewGuid().ToString('N')
        $lf = "`r`n"

        $ms = New-Object System.IO.MemoryStream
        $writer = New-Object System.IO.StreamWriter($ms, [System.Text.Encoding]::UTF8)
        $writer.Write("--$boundary$lf")
        $writer.Write("Content-Disposition: form-data; name=`"chat_id`"$lf$lf$ChatId$lf")
        $writer.Write("--$boundary$lf")
        $writer.Write("Content-Disposition: form-data; name=`"caption`"$lf$lf$Caption$lf")
        $writer.Write("--$boundary$lf")
        $fileName = [System.IO.Path]::GetFileName($PhotoPath)
        $writer.Write("Content-Disposition: form-data; name=`"photo`"; filename=`"$fileName`"$lf")
        $writer.Write("Content-Type: image/jpeg$lf$lf")
        $writer.Flush()

        $fileBytes = [System.IO.File]::ReadAllBytes($PhotoPath)
        $ms.Write($fileBytes, 0, $fileBytes.Length)
        $endBytes = [System.Text.Encoding]::UTF8.GetBytes("$lf--$boundary--$lf")
        $ms.Write($endBytes, 0, $endBytes.Length)
        $bodyBytes = $ms.ToArray()
        $ms.Dispose()

        Invoke-RestMethod -Uri $uri -Method Post -ContentType "multipart/form-data; boundary=$boundary" -Body $bodyBytes -TimeoutSec 15 | Out-Null
    } else {
        $uri = "https://api.telegram.org/bot$BotToken/sendMessage"
        $payload = @{
            chat_id = $ChatId
            text    = $Caption
        } | ConvertTo-Json -Compress
        Invoke-RestMethod -Uri $uri -Method Post -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) -TimeoutSec 15 | Out-Null
    }
}

function Send-WebhookAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry,
        [Parameter(Mandatory = $true)]
        [string]$TextMessage,
        [string]$Format = 'json',
        [string]$BearerToken = '',
        [string]$PhotoPath = '',
        [switch]$IncludePhotoBase64
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    $headers = @{}
    if (-not [string]::IsNullOrWhiteSpace($BearerToken)) {
        $headers['Authorization'] = "Bearer $BearerToken"
    }

    if ($Format -eq 'text') {
        $headers['Title'] = "win-login-watch: $($Entry.category) on $($Entry.computer)"
        Invoke-RestMethod -Uri $Url -Method Post -Headers $headers -ContentType 'text/plain; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($TextMessage)) -TimeoutSec 15 | Out-Null
    } else {
        $payloadObj = @{
            content = $TextMessage
            text    = $TextMessage
            event   = $Entry
        }
        if ($IncludePhotoBase64 -and $PhotoPath -and (Test-Path -LiteralPath $PhotoPath)) {
            $payloadObj['photoFilename'] = [System.IO.Path]::GetFileName($PhotoPath)
            $payloadObj['photoMimeType'] = 'image/jpeg'
            $payloadObj['photoBase64'] = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($PhotoPath))
        }
        $payload = $payloadObj | ConvertTo-Json -Compress -Depth 6
        Invoke-RestMethod -Uri $Url -Method Post -Headers $headers -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($payload)) -TimeoutSec 15 | Out-Null
    }
}

function Send-WatchAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Config,
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Secrets,
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry
    )

    $shouldAlert = ($Entry.category -eq 'failed_login' -and $Config.alerts.alertOnFailedLogin) -or
                   ($Entry.category -eq 'login_success' -and $Config.alerts.alertOnSuccessLogin)

    if (-not $shouldAlert) {
        return
    }

    $msg = Format-AlertMessage -Entry $Entry
    $attachPhoto = if ($Entry.cameraStatus -eq 'captured' -and $Entry.photoPath) { $Entry.photoPath } else { '' }

    if ($Config.alerts.telegram.enabled) {
        $botToken = if ($Secrets.PSObject.Properties['telegramBotToken']) { $Secrets.telegramBotToken } else { '' }
        $chatId = if ($Config.alerts.telegram.chatId) { $Config.alerts.telegram.chatId } else { '' }
        if ($botToken -and $chatId) {
            try {
                Send-TelegramAlert -BotToken $botToken -ChatId $chatId -Caption $msg -PhotoPath $attachPhoto
            } catch {
                Write-Warning "Telegram alert failed: $($_.Exception.Message)"
            }
        }
    }

    if ($Config.alerts.webhook.enabled -and $Config.alerts.webhook.url) {
        $bearer = if ($Secrets.PSObject.Properties['webhookBearerToken']) { $Secrets.webhookBearerToken } else { '' }
        $fmt = if ($Config.alerts.webhook.format) { $Config.alerts.webhook.format } else { 'json' }
        $incPhoto = if ($Config.alerts.webhook.PSObject.Properties['includePhotoBase64']) { [bool]$Config.alerts.webhook.includePhotoBase64 } else { $false }
        try {
            Send-WebhookAlert -Url $Config.alerts.webhook.url -Entry $Entry -TextMessage $msg -Format $fmt -BearerToken $bearer -PhotoPath $attachPhoto -IncludePhotoBase64:$incPhoto
        } catch {
            Write-Warning "Webhook alert failed: $($_.Exception.Message)"
        }
    }
}
