#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$DataDir = 'C:\ProgramData\win-login-watch',
    [switch]$PurgeData
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

foreach ($taskName in @('SystemAudit', 'UserCapture', 'CaptureTest')) {
    $t = Get-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName $taskName -ErrorAction SilentlyContinue
    if ($t) {
        Unregister-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName $taskName -Confirm:$false
        Write-Host "Removed scheduled task \WinLoginWatch\$taskName" -ForegroundColor Cyan
    }
}

try {
    $sched = New-Object -ComObject Schedule.Service
    $sched.Connect()
    $sched.GetFolder('\').DeleteFolder('WinLoginWatch', 0)
} catch {
    Write-Verbose "Task folder cleanup skipped: $($_.Exception.Message)"
}

if ($PurgeData -and (Test-Path -LiteralPath $DataDir)) {
    Remove-Item -LiteralPath $DataDir -Recurse -Force
    Write-Host "Deleted data directory $DataDir" -ForegroundColor Yellow
} else {
    Write-Host "Kept logs/config in $DataDir (pass -PurgeData to delete)." -ForegroundColor Green
}
