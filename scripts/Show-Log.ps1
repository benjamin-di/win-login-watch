#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$LogPath = 'C:\ProgramData\win-login-watch\events.jsonl',
    [int]$Last = 25,
    [switch]$FailedOnly,
    [switch]$Detailed,
    [switch]$Live
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
. (Join-Path $repoRoot 'src\Common.ps1')

if ($Live -or -not (Test-Path -LiteralPath $LogPath)) {
    if (-not $Live) {
        Write-Host "Audit log not found at $LogPath — showing live Windows Hello / Biometrics events (no Admin required)." -ForegroundColor Yellow
    }

    $events = @()
    $queries = @(
        @{ Log = 'Microsoft-Windows-HelloForBusiness/Operational'; XPath = '*[System[(EventID=7001 or EventID=5001)]]' },
        @{ Log = 'Microsoft-Windows-Biometrics/Operational'; XPath = '*[System[(EventID=1605)]]' }
    )

    foreach ($q in $queries) {
        $raw = Get-WinEvent -LogName $q.Log -FilterXPath $q.XPath -MaxEvents $Last -ErrorAction SilentlyContinue
        foreach ($ev in $raw) {
            $events += ConvertFrom-LoginEventXml -EventXml $ev.ToXml()
        }
    }

    if ($FailedOnly) {
        $events = @($events | Where-Object { $_.category -eq 'failed_login' })
    }

    $events |
        Sort-Object timestamp -Descending |
        Select-Object -First $Last timestamp, category, eventId, authMethod, username, reason |
        Format-Table -AutoSize
    exit 0
}

$entries = Get-RecentAuditEntry -LogPath $LogPath -Tail ($Last * 3)
if ($FailedOnly) {
    $entries = @($entries | Where-Object { $_.category -eq 'failed_login' })
}

$selected = @($entries | Select-Object -Last $Last)
if ($Detailed) {
    $selected | Format-List
} else {
    $selected |
        Select-Object `
            @{ Name = 'Time'; Expression = { $_.timestamp } },
            @{ Name = 'Category'; Expression = { $_.category } },
            @{ Name = 'Ev'; Expression = { $_.eventId } },
            @{ Name = 'Method'; Expression = { $_.authMethod } },
            @{ Name = 'Camera'; Expression = { $_.cameraStatus } },
            @{ Name = 'Photo'; Expression = { if ($_.photoPath) { Split-Path -Leaf $_.photoPath } else { '' } } },
            @{ Name = 'Reason'; Expression = { $_.reason } } |
        Format-Table -AutoSize
}
