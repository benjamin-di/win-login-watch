#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Channel,
    [Parameter(Mandatory = $true)]
    [int]$EventId,
    [Parameter(Mandatory = $true)]
    [long]$EventRecordId,
    [ValidateSet('SystemAudit', 'UserCapture')]
    [string]$Mode = 'SystemAudit',
    [string]$ConfigPath = 'C:\ProgramData\win-login-watch\config.json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$srcDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $srcDir 'Common.ps1')
. (Join-Path $srcDir 'Capture-Webcam.ps1')
. (Join-Path $srcDir 'Send-Alert.ps1')

$config = Get-WatchConfig -ConfigPath $ConfigPath
$dataDir = $config.dataDir
$logPath = Join-Path $dataDir 'events.jsonl'
$photosDir = Join-Path $dataDir 'photos'
$pendingFlag = Join-Path $dataDir 'pending-capture.flag'
$secretsPath = Join-Path $dataDir 'secrets.dpapi'

# Fetch the exact triggering event by EventRecordID
$triggerEventId = $EventId
$ev = Get-WinEvent -LogName $Channel -FilterXPath "*[System[(EventRecordID=$EventRecordId)]]" -MaxEvents 1 -ErrorAction Stop
$parsed = ConvertFrom-LoginEventXml -EventXml $ev.ToXml()
if ($parsed.eventId -ne $triggerEventId) {
    Write-Verbose "Trigger EventID ($triggerEventId) differed from record EventID ($($parsed.eventId))."
}

if ($parsed.category -eq 'lock' -and -not $config.logLockEvents) {
    exit 0
}
if ($parsed.category -eq 'other') {
    exit 0
}
if (Test-ShouldIgnoreLoginEvent -Event $parsed) {
    exit 0
}

# In UserCapture (Session 1) mode, only capture photo on failed login / configured unlock and drop into user-writable photos dir
if ($Mode -eq 'UserCapture') {
    if (-not $config.camera.enabled) { exit 0 }
    $wantUserCapture = ($parsed.category -eq 'failed_login' -and $config.camera.captureOnFailedLogin) -or
                       ($parsed.category -eq 'login_success' -and $config.camera.captureOnSuccessLogin)
    if (-not $wantUserCapture) { exit 0 }

    Invoke-WithWatchLock -ScriptBlock {
        $monthDir = Join-Path (Join-Path $dataDir 'user-photos') (Get-Date -Format 'yyyy-MM')
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $outFile = Join-Path $monthDir "$stamp-$($parsed.category)-ev$EventId-s1.jpg"
        $cap = Invoke-WebcamCapture `
            -OutputPath $outFile `
            -FfmpegPath $config.camera.ffmpegPath `
            -PreferredCameras @($config.camera.preferredCameras) `
            -IgnorePatterns @($config.camera.ignoreCameraPatterns) `
            -BlackFrameThreshold $config.camera.blackFrameThreshold `
            -TimeoutSeconds $config.camera.captureTimeoutSeconds

        $meta = [pscustomobject]@{
            timestamp     = $parsed.timestamp
            mode          = 'UserCapture'
            channel       = $Channel
            eventId       = $EventId
            eventRecordId = $EventRecordId
            category      = $parsed.category
            cameraStatus  = $cap.status
            cameraName    = $cap.cameraName
            photoPath     = $cap.photoPath
            durationMs    = $cap.durationMs
            error         = $cap.error
        }
        Write-LoginAuditEntry -LogPath (Join-Path $dataDir 'user-photos\captures.jsonl') -Entry $meta
    }
    exit 0
}

# SystemAudit mode (SYSTEM): dedupe, capture fallback, write hardened JSONL, prune, alert
$entryToAlert = Invoke-WithWatchLock -ScriptBlock {
    $recent = Get-RecentAuditEntry -LogPath $logPath -Tail 100
    if (Test-IsDuplicateEvent -Candidate $parsed -RecentEntries $recent -WindowSeconds $config.dedupeWindowSeconds) {
        return $null
    }

    $refTime = [DateTimeOffset]::Parse($parsed.timestamp, [System.Globalization.CultureInfo]::InvariantCulture)
    $priorFails = Get-RecentFailureCount -RecentEntries $recent -ReferenceTime $refTime -WindowMinutes $config.failureStreakWindowMinutes
    $streak = if ($parsed.category -eq 'failed_login') { $priorFails + 1 } else { 0 }

    $wifi = if ($config.includeWifiSsid) { Get-CurrentWifiSsid } else { '' }

    $cameraStatus = ''
    $cameraName = ''
    $photoPath = ''
    $cameraError = ''

    $hasPending = (Test-Path -LiteralPath $pendingFlag) -and $config.camera.captureOnNextUnlockAfterFailedCapture
    $wantCapture = $config.camera.enabled -and (
        ($parsed.category -eq 'failed_login' -and $config.camera.captureOnFailedLogin) -or
        ($parsed.category -eq 'login_success' -and ($config.camera.captureOnSuccessLogin -or $hasPending))
    )

    if ($wantCapture) {
        $monthDir = Join-Path $photosDir (Get-Date -Format 'yyyy-MM')
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $outFile = Join-Path $monthDir "$stamp-$($parsed.category)-ev$EventId.jpg"
        $cap = Invoke-WebcamCapture `
            -OutputPath $outFile `
            -FfmpegPath $config.camera.ffmpegPath `
            -PreferredCameras @($config.camera.preferredCameras) `
            -IgnorePatterns @($config.camera.ignoreCameraPatterns) `
            -BlackFrameThreshold $config.camera.blackFrameThreshold `
            -TimeoutSeconds $config.camera.captureTimeoutSeconds

        $cameraStatus = $cap.status
        $cameraName = $cap.cameraName
        $photoPath = $cap.photoPath
        $cameraError = $cap.error

        if ($parsed.category -eq 'failed_login' -and $cameraStatus -ne 'captured' -and $config.camera.captureOnNextUnlockAfterFailedCapture) {
            Set-Content -LiteralPath $pendingFlag -Value $parsed.timestamp -Encoding UTF8 -ErrorAction SilentlyContinue
        } elseif ($parsed.category -eq 'login_success' -and $hasPending) {
            Remove-Item -LiteralPath $pendingFlag -Force -ErrorAction SilentlyContinue
        }
    }

    $entry = [pscustomobject]@{
        timestamp      = $parsed.timestamp
        computer       = $parsed.computer
        channel        = $parsed.channel
        eventId        = $parsed.eventId
        eventRecordId  = $parsed.eventRecordId
        category       = $parsed.category
        authMethod     = $parsed.authMethod
        username       = $parsed.username
        logonType      = $parsed.logonType
        status         = $parsed.status
        subStatus      = $parsed.subStatus
        reason         = $parsed.reason
        sourceIp       = $parsed.sourceIp
        processName    = $parsed.processName
        lockoutCounter = $parsed.lockoutCounter
        failureStreak  = $streak
        wifiSsid       = $wifi
        cameraStatus   = $cameraStatus
        cameraName     = $cameraName
        photoPath      = $photoPath
        cameraError    = $cameraError
    }

    Write-LoginAuditEntry -LogPath $logPath -Entry $entry
    Invoke-RetentionPrune -PhotosDir $photosDir -RetentionDays $config.retention.days -MaxPhotoStorageMB $config.retention.maxPhotoStorageMB

    return $entry
}

# Send off-box alerts outside the mutex so network timeouts never block subsequent events
if ($entryToAlert) {
    $secrets = Get-WatchSecret -SecretsPath $secretsPath
    Send-WatchAlert -Config $config -Secrets $secrets -Entry $entryToAlert
}
