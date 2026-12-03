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
    $logonTypeProp = $Entry.PSObject.Properties['logonType']
    $logonTypeVal = if ($logonTypeProp) { [string]$logonTypeProp.Value } else { '' }
    $processProp = $Entry.PSObject.Properties['processName']
    $processVal = if ($processProp) { [string]$processProp.Value } else { '' }

    if ($Entry.reason) { $lines += "Reason: $($Entry.reason)" }
    if ($logonTypeVal) { $lines += "Logon Type: $logonTypeVal" }
    if ($processVal) { $lines += "Process: $processVal" }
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

function ConvertTo-HtmlEncoded {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [string]$Text = ''
    )

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Format-AlertEmailSubject {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry
    )

    if ($Entry.category -eq 'failed_login') {
        $reasonPart = if ($Entry.reason) { " ($($Entry.reason))" } else { '' }
        $streakPart = if ($Entry.failureStreak -and $Entry.failureStreak -gt 1) { " — Attempt #$($Entry.failureStreak)" } else { '' }
        return "[SECURITY ALERT] Failed login on $($Entry.computer)$reasonPart$streakPart"
    }
    if ($Entry.category -eq 'login_success') {
        return "[Login] $($Entry.computer) unlocked via $($Entry.authMethod)"
    }
    return "[win-login-watch] $($Entry.category) on $($Entry.computer)"
}

function Format-AlertEmailHtml {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry,
        [string]$InlinePhotoCid = ''
    )

    $isFail = ($Entry.category -eq 'failed_login')
    $bannerBg = if ($isFail) { '#b91c1c' } else { '#047857' }
    $badgeBg = if ($isFail) { '#fef2f2' } else { '#ecfdf5' }
    $badgeFg = if ($isFail) { '#991b1b' } else { '#065f46' }
    $title = if ($isFail) { 'Failed Login Attempt Detected' } else { 'Device Sign-In / Unlock' }

    $computer = ConvertTo-HtmlEncoded $Entry.computer
    $timestamp = ConvertTo-HtmlEncoded ([string]$Entry.timestamp)
    $user = ConvertTo-HtmlEncoded $Entry.username
    $method = ConvertTo-HtmlEncoded "$($Entry.authMethod) (Event $($Entry.eventId))"
    $channel = ConvertTo-HtmlEncoded $Entry.channel
    $reason = ConvertTo-HtmlEncoded $Entry.reason
    $statusCodes = if ($Entry.status -or $Entry.subStatus) {
        ConvertTo-HtmlEncoded ("$($Entry.status) / $($Entry.subStatus)".Trim(' /'))
    } else { '' }
    $wifi = ConvertTo-HtmlEncoded $Entry.wifiSsid
    $srcIp = ConvertTo-HtmlEncoded $Entry.sourceIp
    $logonTypeProp = $Entry.PSObject.Properties['logonType']
    $logonType = if ($logonTypeProp) { ConvertTo-HtmlEncoded ([string]$logonTypeProp.Value) } else { '' }
    $processProp = $Entry.PSObject.Properties['processName']
    $processName = if ($processProp) { ConvertTo-HtmlEncoded ([string]$processProp.Value) } else { '' }
    $camStatus = ConvertTo-HtmlEncoded $Entry.cameraStatus
    $camName = ConvertTo-HtmlEncoded $Entry.cameraName
    $photoLeaf = if ($Entry.photoPath) { ConvertTo-HtmlEncoded (Split-Path -Leaf $Entry.photoPath) } else { '' }

    $rows = @()
    $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;width:160px;border-bottom:1px solid #e5e7eb;'>Device</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$computer</td></tr>"
    $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Time</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$timestamp</td></tr>"
    $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>User</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$user</td></tr>"
    $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Auth Method</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$method</td></tr>"
    if ($logonType) {
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Logon Type</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$logonType</td></tr>"
    }
    if ($reason) {
        $reasonVal = if ($statusCodes) { "$reason <span style='color:#6b7280;font-size:12px;'>($statusCodes)</span>" } else { $reason }
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Reason</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$reasonVal</td></tr>"
    }
    if ($processName) {
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Process</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'><code>$processName</code></td></tr>"
    }
    if ($Entry.failureStreak -and $Entry.failureStreak -gt 0) {
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Failure Streak</td><td style='padding:8px 12px;color:#991b1b;font-weight:600;border-bottom:1px solid #e5e7eb;'>$($Entry.failureStreak) in last 5 min</td></tr>"
    }
    if ($null -ne $Entry.lockoutCounter -and $Entry.lockoutCounter -gt 0) {
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Lockout Counter</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$($Entry.lockoutCounter)</td></tr>"
    }
    if ($wifi) {
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Wi-Fi Network</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$wifi</td></tr>"
    }
    if ($srcIp) {
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Source IP</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$srcIp</td></tr>"
    }
    if ($camStatus) {
        $camText = if ($camName) { "$camStatus ($camName)" } else { $camStatus }
        if ($photoLeaf) { $camText += " — attached as <code>$photoLeaf</code>" }
        $rows += "<tr><td style='padding:8px 12px;color:#6b7280;font-weight:600;border-bottom:1px solid #e5e7eb;'>Camera</td><td style='padding:8px 12px;color:#111827;border-bottom:1px solid #e5e7eb;'>$camText</td></tr>"
    }

    $tableRows = $rows -join "`n"
    $badgeText = if ($isFail) { 'ACTION: Verify this was you' } else { 'AUDIT: Recorded sign-in' }
    $photoBlock = if ($InlinePhotoCid) {
        @"
    <tr>
      <td style="padding:10px 20px 6px 20px;">
        <img src="cid:$InlinePhotoCid" alt="Webcam capture" style="display:block;width:100%;max-width:560px;height:auto;border-radius:6px;border:1px solid #e5e7eb;" />
      </td>
    </tr>
"@
    } else { '' }

    return @"
<!DOCTYPE html>
<html>
<body style="margin:0;padding:16px;background-color:#f3f4f6;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,Helvetica,Arial,sans-serif;">
  <table role="presentation" cellpadding="0" cellspacing="0" style="max-width:600px;width:100%;margin:0 auto;background:#ffffff;border-radius:8px;overflow:hidden;border:1px solid #e5e7eb;">
    <tr>
      <td style="background:$bannerBg;color:#ffffff;padding:18px 20px;">
        <div style="font-size:12px;letter-spacing:0.06em;text-transform:uppercase;opacity:0.9;">win-login-watch</div>
        <div style="font-size:20px;font-weight:700;margin-top:4px;">$title</div>
      </td>
    </tr>
    <tr>
      <td style="padding:14px 20px 6px 20px;">
        <span style="display:inline-block;background:$badgeBg;color:$badgeFg;font-size:12px;font-weight:600;padding:4px 10px;border-radius:999px;">$badgeText</span>
      </td>
    </tr>
$photoBlock
    <tr>
      <td style="padding:10px 20px 18px 20px;">
        <table role="presentation" cellpadding="0" cellspacing="0" style="width:100%;border-collapse:collapse;font-size:14px;">
          $tableRows
        </table>
      </td>
    </tr>
    <tr>
      <td style="background:#f9fafb;padding:12px 20px;color:#6b7280;font-size:12px;border-top:1px solid #e5e7eb;">
        Event Record #$($Entry.eventRecordId) &middot; Channel: $channel
      </td>
    </tr>
  </table>
</body>
</html>
"@
}

function Send-SmtpEmailAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SmtpHost,
        [int]$Port = 587,
        [bool]$UseStartTls = $true,
        [Parameter(Mandatory = $true)]
        [System.Net.NetworkCredential]$NetworkCredential,
        [Parameter(Mandatory = $true)]
        [string]$From,
        [Parameter(Mandatory = $true)]
        [string[]]$To,
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry,
        [string]$PhotoPath = ''
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    $hasPhoto = ($PhotoPath -and (Test-Path -LiteralPath $PhotoPath))
    $cid = if ($hasPhoto) { 'webcam-photo' } else { '' }
    $plainText = Format-AlertMessage -Entry $Entry
    $htmlBody = Format-AlertEmailHtml -Entry $Entry -InlinePhotoCid $cid

    $mail = New-Object System.Net.Mail.MailMessage
    $smtp = $null
    try {
        $mail.From = New-Object System.Net.Mail.MailAddress($From, 'win-login-watch')
        foreach ($recipient in $To) {
            if (-not [string]::IsNullOrWhiteSpace($recipient)) {
                $mail.To.Add($recipient.Trim())
            }
        }
        $mail.Subject = Format-AlertEmailSubject -Entry $Entry
        $mail.SubjectEncoding = [System.Text.Encoding]::UTF8
        $mail.Priority = if ($Entry.category -eq 'failed_login') {
            [System.Net.Mail.MailPriority]::High
        } else {
            [System.Net.Mail.MailPriority]::Normal
        }

        $plainView = [System.Net.Mail.AlternateView]::CreateAlternateViewFromString($plainText, [System.Text.Encoding]::UTF8, 'text/plain')
        $htmlView = [System.Net.Mail.AlternateView]::CreateAlternateViewFromString($htmlBody, [System.Text.Encoding]::UTF8, 'text/html')

        if ($hasPhoto) {
            $linked = New-Object System.Net.Mail.LinkedResource($PhotoPath, 'image/jpeg')
            $linked.ContentId = $cid
            $linked.ContentType.Name = [System.IO.Path]::GetFileName($PhotoPath)
            $linked.TransferEncoding = [System.Net.Mime.TransferEncoding]::Base64
            $htmlView.LinkedResources.Add($linked)

            # Also attach the JPEG so mobile/desktop clients allow one-tap Save Image
            $att = New-Object System.Net.Mail.Attachment($PhotoPath, 'image/jpeg')
            $att.Name = [System.IO.Path]::GetFileName($PhotoPath)
            $mail.Attachments.Add($att)
        }

        $mail.AlternateViews.Add($plainView)
        $mail.AlternateViews.Add($htmlView)

        $smtp = New-Object System.Net.Mail.SmtpClient($SmtpHost, $Port)
        $smtp.EnableSsl = $UseStartTls
        $smtp.Timeout = 20000
        $smtp.DeliveryMethod = [System.Net.Mail.SmtpDeliveryMethod]::Network
        $smtp.UseDefaultCredentials = $false
        $smtp.Credentials = $NetworkCredential
        $smtp.Send($mail)
    } finally {
        if ($smtp) { $smtp.Dispose() }
        if ($mail) { $mail.Dispose() }
    }
}

function Send-McpEmailAlert {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,
        [Parameter(Mandatory = $true)]
        [string]$BearerToken,
        [Parameter(Mandatory = $true)]
        [string[]]$To,
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry,
        [string]$ToolName = 'outlook_send_with_attachments',
        [hashtable]$ExtraHeaders = @{},
        [string]$PhotoPath = ''
    )

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    $headers = @{
        'Authorization' = "Bearer $BearerToken"
        'Accept'        = 'application/json, text/event-stream'
    }
    foreach ($k in $ExtraHeaders.Keys) {
        $headers[$k] = [string]$ExtraHeaders[$k]
    }

    $argsObj = @{
        to         = @($To)
        subject    = (Format-AlertEmailSubject -Entry $Entry)
        body       = (Format-AlertEmailHtml -Entry $Entry)
        is_html    = $true
        importance = if ($Entry.category -eq 'failed_login') { 'high' } else { 'normal' }
    }

    if ($PhotoPath -and (Test-Path -LiteralPath $PhotoPath)) {
        $argsObj['attachments'] = @(
            @{
                name           = [System.IO.Path]::GetFileName($PhotoPath)
                content_base64 = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($PhotoPath))
                content_type   = 'image/jpeg'
            }
        )
    }

    $rpc = @{
        jsonrpc = '2.0'
        id      = 1
        method  = 'tools/call'
        params  = @{
            name      = $ToolName
            arguments = $argsObj
        }
    } | ConvertTo-Json -Compress -Depth 8

    $resp = Invoke-RestMethod -Uri $Url -Method Post -Headers $headers -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($rpc)) -TimeoutSec 20
    if ($resp -and $resp.PSObject.Properties['error'] -and $resp.error) {
        throw "MCP JSON-RPC error: $($resp.error | ConvertTo-Json -Compress)"
    }
    if ($resp -and $resp.PSObject.Properties['result'] -and $resp.result -and $resp.result.PSObject.Properties['isError'] -and $resp.result.isError) {
        throw "MCP tool error: $($resp.result | ConvertTo-Json -Compress)"
    }
    return $resp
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

    $alertLog = if ($Config.PSObject.Properties['dataDir'] -and $Config.dataDir) {
        Join-Path $Config.dataDir 'alerts.log'
    } else { '' }

    if ($Config.alerts.PSObject.Properties['mcpEmail'] -and $Config.alerts.mcpEmail.enabled -and $Config.alerts.mcpEmail.url) {
        $mcpToken = if ($Secrets.PSObject.Properties['mcpEmailToken']) { $Secrets.mcpEmailToken } else { '' }
        $toList = @($Config.alerts.mcpEmail.to)
        if ($mcpToken -and $toList.Count -gt 0) {
            $toolName = if ($Config.alerts.mcpEmail.toolName) { $Config.alerts.mcpEmail.toolName } else { 'outlook_send_with_attachments' }
            $extraHeaders = @{}
            if ($Config.alerts.mcpEmail.PSObject.Properties['headers'] -and $Config.alerts.mcpEmail.headers) {
                foreach ($p in $Config.alerts.mcpEmail.headers.PSObject.Properties) {
                    $extraHeaders[$p.Name] = [string]$p.Value
                }
            }
            $emailPhoto = if ($Config.alerts.mcpEmail.attachPhoto) { $attachPhoto } else { '' }
            try {
                Send-McpEmailAlert -Url $Config.alerts.mcpEmail.url -BearerToken $mcpToken -To $toList -Entry $Entry -ToolName $toolName -ExtraHeaders $extraHeaders -PhotoPath $emailPhoto | Out-Null
                if ($alertLog) {
                    Add-Content -LiteralPath $alertLog -Value "$([DateTimeOffset]::Now.ToString('o')) [OK] mcpEmail sent to $($toList -join ',') (photo=$([bool]$emailPhoto))" -Encoding UTF8 -ErrorAction SilentlyContinue
                }
            } catch {
                $errMsg = "MCP email alert failed: $($_.Exception.Message)"
                Write-Warning $errMsg
                if ($alertLog) {
                    Add-Content -LiteralPath $alertLog -Value "$([DateTimeOffset]::Now.ToString('o')) [ERR] $errMsg" -Encoding UTF8 -ErrorAction SilentlyContinue
                }
            }
        }
    }

    if ($Config.alerts.PSObject.Properties['smtp'] -and $Config.alerts.smtp.enabled -and $Config.alerts.smtp.host) {
        $smtpPass = if ($Secrets.PSObject.Properties['smtpPassword']) { $Secrets.smtpPassword } else { '' }
        $smtpTo = @($Config.alerts.smtp.to)
        $smtpUser = if ($Config.alerts.smtp.username) { $Config.alerts.smtp.username } else { $Config.alerts.smtp.from }
        $smtpFrom = if ($Config.alerts.smtp.from) { $Config.alerts.smtp.from } else { $smtpUser }
        $smtpPort = if ($Config.alerts.smtp.port) { [int]$Config.alerts.smtp.port } else { 587 }
        $smtpTls = if ($Config.alerts.smtp.PSObject.Properties['useStartTls']) { [bool]$Config.alerts.smtp.useStartTls } else { $true }
        $smtpPhoto = if ($Config.alerts.smtp.attachPhoto) { $attachPhoto } else { '' }

        if ($smtpPass -and $smtpUser -and $smtpTo.Count -gt 0) {
            try {
                $netCred = New-Object System.Net.NetworkCredential($smtpUser, $smtpPass)
                Send-SmtpEmailAlert `
                    -SmtpHost $Config.alerts.smtp.host `
                    -Port $smtpPort `
                    -UseStartTls $smtpTls `
                    -NetworkCredential $netCred `
                    -From $smtpFrom `
                    -To $smtpTo `
                    -Entry $Entry `
                    -PhotoPath $smtpPhoto
                if ($alertLog) {
                    Add-Content -LiteralPath $alertLog -Value "$([DateTimeOffset]::Now.ToString('o')) [OK] smtp sent to $($smtpTo -join ',') (photo=$([bool]$smtpPhoto))" -Encoding UTF8 -ErrorAction SilentlyContinue
                }
            } catch {
                $errMsg = "SMTP email alert failed: $($_.Exception.Message)"
                Write-Warning $errMsg
                if ($alertLog) {
                    Add-Content -LiteralPath $alertLog -Value "$([DateTimeOffset]::Now.ToString('o')) [ERR] $errMsg" -Encoding UTF8 -ErrorAction SilentlyContinue
                }
            }
        }
    }
}
