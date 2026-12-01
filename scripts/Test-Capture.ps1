#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$ConfigPath = 'C:\ProgramData\win-login-watch\config.json',
    [switch]$TestSystemSession
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
. (Join-Path $repoRoot 'src\Common.ps1')
. (Join-Path $repoRoot 'src\Capture-Webcam.ps1')

$ffmpegPath = ''
$preferred = @()
$ignore = @('*IR*', '*Virtual*', '*OBS*')
$threshold = 12.0

if (Test-Path -LiteralPath $ConfigPath) {
    $cfg = Get-WatchConfig -ConfigPath $ConfigPath
    $ffmpegPath = $cfg.camera.ffmpegPath
    $preferred = @($cfg.camera.preferredCameras)
    $ignore = @($cfg.camera.ignoreCameraPatterns)
    $threshold = $cfg.camera.blackFrameThreshold
}

$outDir = Join-Path $env:TEMP 'win-login-watch-test'
$userPhoto = Join-Path $outDir "user-session-$(Get-Date -Format 'HHmmss').jpg"

Write-Host '=== 1. User Session (Session 1) Capture Test ===' -ForegroundColor Cyan
$res = Invoke-WebcamCapture -OutputPath $userPhoto -FfmpegPath $ffmpegPath -PreferredCameras $preferred -IgnorePatterns $ignore -BlackFrameThreshold $threshold
$res | Format-List

if ($TestSystemSession) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Warning 'Re-run as Administrator to test SYSTEM (Session 0) capture.'
        exit 1
    }

    Write-Host '=== 2. SYSTEM (Session 0) Capture Test ===' -ForegroundColor Cyan
    $sysOut = 'C:\ProgramData\win-login-watch\photos\system-session0-test.jpg'
    $sysLog = 'C:\ProgramData\win-login-watch\photos\system-session0-test.json'
    $capScript = Join-Path $repoRoot 'src\Capture-Webcam.ps1'

    $cmd = ". '$capScript'; `$r = Invoke-WebcamCapture -OutputPath '$sysOut' -FfmpegPath '$ffmpegPath'; `$r | ConvertTo-Json | Set-Content -LiteralPath '$sysLog' -Encoding UTF8"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"$cmd`""
    $principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName 'CaptureTest' -Action $action -Principal $principal -Force | Out-Null
    Start-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName 'CaptureTest'

    Start-Sleep -Seconds 4
    if (Test-Path -LiteralPath $sysLog) {
        Get-Content -LiteralPath $sysLog -Raw | ConvertFrom-Json | Format-List
    } else {
        Write-Warning "No result written yet to $sysLog (check Task Scheduler \WinLoginWatch\CaptureTest)."
    }
    Unregister-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName 'CaptureTest' -Confirm:$false -ErrorAction SilentlyContinue
}
