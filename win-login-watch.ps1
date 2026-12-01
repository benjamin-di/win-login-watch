#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('setup', 'status', 'log', 'report', 'test', 'uninstall', 'help')]
    [string]$Command = 'help',
    [int]$Last = 30,
    [switch]$FailedOnly,
    [switch]$Detailed,
    [switch]$Live,
    [string]$OutPath = '',
    [switch]$NoOpen,
    [switch]$PurgeData,
    [string]$DataDir = 'C:\ProgramData\win-login-watch'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptsDir = Join-Path $repoRoot 'scripts'
$srcDir = Join-Path $repoRoot 'src'
$configPath = Join-Path $DataDir 'config.json'

. (Join-Path $srcDir 'Common.ps1')
. (Join-Path $srcDir 'Capture-Webcam.ps1')
. (Join-Path $srcDir 'Report.ps1')

function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Read-MaskedSecret {
    param([string]$Prompt)
    $sec = Read-Host -Prompt $Prompt -AsSecureString
    if (-not $sec) { return '' }
    return (New-Object System.Net.NetworkCredential('', $sec)).Password
}

function Show-Usage {
    Write-Host @"
win-login-watch — Auditable Windows login & failed-PIN monitor

Usage:
  .\win-login-watch.ps1 setup                 Guided interactive install + camera & alert setup (Admin)
  .\win-login-watch.ps1 status                Health check (auditpol, tasks, camera, alerts, disk)
  .\win-login-watch.ps1 log [-FailedOnly] [-Detailed] [-Live] [-Last 25]
  .\win-login-watch.ps1 report [-Last 30] [-OutPath path.html] [-NoOpen]
  .\win-login-watch.ps1 test                  Test camera capture (Session 1 & 0) + alert delivery (Admin)
  .\win-login-watch.ps1 uninstall [-PurgeData]
"@
}

switch ($Command) {
    'help' {
        Show-Usage
    }

    'log' {
        $params = @{ Last = $Last }
        if ($FailedOnly) { $params['FailedOnly'] = $true }
        if ($Detailed) { $params['Detailed'] = $true }
        if ($Live) { $params['Live'] = $true }
        & (Join-Path $scriptsDir 'Show-Log.ps1') @params
    }

    'status' {
        Write-Host "`n=== win-login-watch status ===" -ForegroundColor Cyan

        # 1. Audit policy (requires admin to read)
        if (Test-IsAdmin) {
            $auditChecks = @(
                @{ Name = 'Logon'; Guid = '{0CCE9215-69AE-11D9-BED3-505054503030}' },
                @{ Name = 'Credential Validation'; Guid = '{0CCE923F-69AE-11D9-BED3-505054503030}' },
                @{ Name = 'Other Logon/Logoff'; Guid = '{0CCE921C-69AE-11D9-BED3-505054503030}' }
            )
            foreach ($ac in $auditChecks) {
                $out = (& auditpol /get /subcategory:$($ac.Guid) 2>&1) -join ' '
                $ok = ($out -match 'Success and Failure')
                $mark = if ($ok) { '[OK]' } else { '[WARN]' }
                $color = if ($ok) { 'Green' } else { 'Yellow' }
                Write-Host "  $mark Audit policy: $($ac.Name)" -ForegroundColor $color
            }
        } else {
            Write-Host '  [INFO] Run as Administrator to inspect auditpol and SYSTEM task status.' -ForegroundColor Yellow
        }

        # 2. Scheduled tasks
        $isAdminNow = Test-IsAdmin
        foreach ($tName in @('SystemAudit', 'UserCapture')) {
            if ($tName -eq 'SystemAudit' -and -not $isAdminNow) { continue }
            $t = Get-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName $tName -ErrorAction SilentlyContinue
            if ($t) {
                $info = Get-ScheduledTaskInfo -TaskPath '\WinLoginWatch\' -TaskName $tName -ErrorAction SilentlyContinue
                $lastRun = if ($info) { $info.LastRunTime } else { 'n/a' }
                $lastRes = if ($info) { $info.LastTaskResult } else { 'n/a' }
                Write-Host "  [OK] Task \WinLoginWatch\$tName ($($t.State), lastRun=$lastRun, exit=$lastRes)" -ForegroundColor Green
            } elseif ($tName -eq 'SystemAudit') {
                Write-Host "  [MISSING] Task \WinLoginWatch\$tName (run setup)" -ForegroundColor Red
            }
        }

        # 3. Config, ffmpeg, cameras
        if (Test-Path -LiteralPath $configPath) {
            $cfg = Get-WatchConfig -ConfigPath $configPath
            $ffOk = ($cfg.camera.ffmpegPath -and (Test-Path -LiteralPath $cfg.camera.ffmpegPath))
            if ($ffOk) {
                $devs = @(Get-DirectShowVideoDevice -FfmpegPath $cfg.camera.ffmpegPath)
                $eligible = @(Get-OrderedCameraList -AvailableDevices $devs -PreferredCameras @($cfg.camera.preferredCameras) -IgnorePatterns @($cfg.camera.ignoreCameraPatterns))
                Write-Host "  [OK] ffmpeg pinned ($($cfg.camera.ffmpegPath)); cameras: $($eligible -join ', ')" -ForegroundColor Green
            } else {
                Write-Host '  [WARN] ffmpeg not pinned (log/alerts still work; camera disabled)' -ForegroundColor Yellow
            }

            $enabledAlerts = @()
            if ($cfg.alerts.PSObject.Properties['smtp'] -and $cfg.alerts.smtp.enabled) { $enabledAlerts += "SMTP ($($cfg.alerts.smtp.host))" }
            if ($cfg.alerts.telegram.enabled) { $enabledAlerts += 'Telegram' }
            if ($cfg.alerts.webhook.enabled) { $enabledAlerts += 'Webhook' }
            if ($cfg.alerts.PSObject.Properties['mcpEmail'] -and $cfg.alerts.mcpEmail.enabled) { $enabledAlerts += 'MCP Email' }
            $alertSummary = if ($enabledAlerts.Count -gt 0) { $enabledAlerts -join ', ' } else { 'Local log only' }
            Write-Host "  [OK] Alerts: $alertSummary" -ForegroundColor Green

            if ($isAdminNow) {
                $photosDir = Join-Path $DataDir 'photos'
                if (Test-Path -LiteralPath $photosDir) {
                    $pFiles = @(Get-ChildItem -LiteralPath $photosDir -Recurse -File -ErrorAction SilentlyContinue)
                    $sumBytes = ($pFiles | Measure-Object -Property Length -Sum).Sum
                    if ($null -eq $sumBytes) { $sumBytes = 0 }
                    $mb = [Math]::Round(($sumBytes / 1MB), 2)
                    Write-Host "  [OK] Photos: $($pFiles.Count) file(s), ${mb} MB / $($cfg.retention.maxPhotoStorageMB) MB cap" -ForegroundColor Green
                }

                $alertLog = Join-Path $DataDir 'alerts.log'
                if (Test-Path -LiteralPath $alertLog) {
                    $lastAlert = (Get-Content -LiteralPath $alertLog -Tail 1 -ErrorAction SilentlyContinue)
                    Write-Host "  [INFO] Last alert log: $lastAlert" -ForegroundColor Gray
                }
            }
        } else {
            Write-Host "  [MISSING] Config not found at $configPath (run setup)" -ForegroundColor Red
        }
    }

    'report' {
        $logPath = Join-Path $DataDir 'events.jsonl'
        if (-not (Test-Path -LiteralPath $logPath)) {
            throw "Audit log not found at $logPath (run as Administrator after setup)."
        }

        $entries = @(Get-RecentAuditEntry -LogPath $logPath -Tail ($Last * 2) | Select-Object -Last $Last)
        $html = Format-LoginWatchHtmlReport -Entries $entries

        if (-not $OutPath) {
            $OutPath = Join-Path $env:TEMP 'win-login-watch-report.html'
        }
        Set-Content -LiteralPath $OutPath -Value $html -Encoding UTF8
        Write-Host "Wrote visual report to $OutPath ($($entries.Count) events)." -ForegroundColor Green
        Write-Host 'Privacy note: this HTML file contains embedded photo thumbnails — delete it after viewing if saved in Temp.' -ForegroundColor Yellow
        if (-not $NoOpen) {
            Start-Process -FilePath $OutPath
        }
    }

    'test' {
        if (-not (Test-IsAdmin)) {
            throw 'Run as Administrator to test SYSTEM (Session 0) capture and DPAPI alerts.'
        }
        & (Join-Path $scriptsDir 'Test-Capture.ps1') -TestSystemSession
        & (Join-Path $scriptsDir 'Test-Alert.ps1')
    }

    'uninstall' {
        if (-not (Test-IsAdmin)) {
            throw 'Run as Administrator to uninstall scheduled tasks.'
        }
        & (Join-Path $scriptsDir 'Uninstall.ps1') -DataDir $DataDir -PurgeData:$PurgeData
    }

    'setup' {
        if (-not (Test-IsAdmin)) {
            throw 'Setup requires an Administrator PowerShell window.'
        }

        Write-Host "`n=== win-login-watch Interactive Setup ===" -ForegroundColor Cyan
        $wantCam = (Read-Host 'Enable webcam capture on failed logins? [Y/n]').Trim()
        $installFfmpeg = ($wantCam -eq '' -or $wantCam -match '^[Yy]')

        $wantSuccessCam = (Read-Host 'Also capture photos on normal unlocks? (Not recommended daily) [y/N]').Trim()
        $enableSuccess = ($wantSuccessCam -match '^[Yy]')

        & (Join-Path $scriptsDir 'Install.ps1') -DataDir $DataDir -InstallFfmpeg:$installFfmpeg -EnableSuccessCapture:$enableSuccess

        if ($installFfmpeg) {
            Write-Host "`nTesting webcam capture (Session 1 & SYSTEM Session 0)..." -ForegroundColor Cyan
            & (Join-Path $scriptsDir 'Test-Capture.ps1') -TestSystemSession
        }

        Write-Host "`nChoose off-box alert channel:" -ForegroundColor Cyan
        Write-Host '  [1] Email via SMTP (Gmail App Password / Fastmail / Custom — inline photo)'
        Write-Host '  [2] Telegram Bot (photo + caption to your phone)'
        Write-Host '  [3] Generic Webhook / ntfy.sh'
        Write-Host '  [4] Local log only (skip alerts)'
        $choice = (Read-Host 'Select [1-4] (default 4)').Trim()

        $configuredAlert = $false
        switch ($choice) {
            '1' {
                $smtpHost = (Read-Host 'SMTP host (default smtp.gmail.com)').Trim()
                if (-not $smtpHost) { $smtpHost = 'smtp.gmail.com' }
                $smtpPortRaw = (Read-Host 'SMTP port (default 587)').Trim()
                $smtpPort = if ($smtpPortRaw -match '^\d+$') { [int]$smtpPortRaw } else { 587 }
                $smtpUser = (Read-Host 'SMTP username / email').Trim()
                $smtpPass = Read-MaskedSecret 'SMTP password / App Password (masked)'
                $smtpTo = (Read-Host "Alert recipient email (default $smtpUser)").Trim()
                if (-not $smtpTo) { $smtpTo = $smtpUser }

                & (Join-Path $scriptsDir 'Set-Secrets.ps1') -DataDir $DataDir -SmtpHost $smtpHost -SmtpPort $smtpPort -SmtpUsername $smtpUser -SmtpSecret $smtpPass -SmtpTo $smtpTo
                $configuredAlert = $true
            }
            '2' {
                $botToken = Read-MaskedSecret 'Telegram Bot Token (masked)'
                $chatId = (Read-Host 'Telegram Chat ID').Trim()
                & (Join-Path $scriptsDir 'Set-Secrets.ps1') -DataDir $DataDir -TelegramBotToken $botToken -TelegramChatId $chatId
                $configuredAlert = $true
            }
            '3' {
                $whUrl = (Read-Host 'Webhook URL (e.g. https://ntfy.sh/your-topic)').Trim()
                $whFmt = (Read-Host 'Format: json or text (default json; use text for ntfy)').Trim()
                if ($whFmt -notin @('json', 'text')) { $whFmt = 'json' }
                $whBearer = Read-MaskedSecret 'Optional Bearer token (press Enter to skip)'
                & (Join-Path $scriptsDir 'Set-Secrets.ps1') -DataDir $DataDir -WebhookUrl $whUrl -WebhookFormat $whFmt -WebhookBearerToken $whBearer
                $configuredAlert = $true
            }
            default {
                Write-Host 'Keeping local-only logging.' -ForegroundColor Green
            }
        }

        if ($configuredAlert) {
            Write-Host "`nSending live test alert..." -ForegroundColor Cyan
            & (Join-Path $scriptsDir 'Test-Alert.ps1') -ConfigPath $configPath
        }

        Write-Host "`nSetup complete! Next commands:" -ForegroundColor Green
        Write-Host '  .\win-login-watch.ps1 status'
        Write-Host '  .\win-login-watch.ps1 log'
        Write-Host '  .\win-login-watch.ps1 report'
    }
}
