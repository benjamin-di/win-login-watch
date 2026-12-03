#Requires -Version 5.1
Set-StrictMode -Version Latest

$script:DpapiEntropy = [System.Text.Encoding]::UTF8.GetBytes('win-login-watch-v1-entropy')

function Resolve-NtStatus {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [string]$HexCode
    )

    if ([string]::IsNullOrWhiteSpace($HexCode)) {
        return ''
    }

    $normalized = $HexCode.Trim().ToLowerInvariant()
    $map = @{
        '0xc000006a' = 'Wrong password'
        '0xc000006d' = 'Authentication failed (bad username or credential)'
        '0xc0000064' = 'User account does not exist'
        '0xc000006f' = 'Logon outside allowed hours'
        '0xc0000070' = 'Workstation restriction'
        '0xc0000071' = 'Password expired'
        '0xc0000072' = 'Account disabled'
        '0xc0000193' = 'Account expired'
        '0xc0000224' = 'User must change password at next logon'
        '0xc0000234' = 'Account locked out'
        '0xc0000380' = 'Invalid Windows Hello PIN / gesture'
        '0xc0000413' = 'Authentication firewall restriction'
        '0x0'        = 'None'
    }

    if ($map.ContainsKey($normalized)) {
        return $map[$normalized]
    }
    return "Code $HexCode"
}

function Resolve-LogonType {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [string]$LogonType
    )

    $map = @{
        '2'  = 'Interactive'
        '3'  = 'Network'
        '4'  = 'Batch'
        '5'  = 'Service'
        '7'  = 'Unlock'
        '8'  = 'NetworkCleartext'
        '9'  = 'NewCredentials'
        '10' = 'RemoteInteractive (RDP)'
        '11' = 'CachedInteractive'
    }

    if ($LogonType -and $map.ContainsKey($LogonType)) {
        return $map[$LogonType]
    }
    return $LogonType
}

function ConvertFrom-LoginEventXml {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$EventXml
    )

    [xml]$doc = $EventXml
    $sys = $doc.Event.System
    $eventId = [int]$sys.EventID
    $channel = [string]$sys.Channel
    $recordId = [long]$sys.EventRecordID
    $computer = [string]$sys.Computer
    $timeRaw = [string]$sys.TimeCreated.SystemTime
    $timestamp = if ($timeRaw) {
        ([DateTimeOffset]::Parse($timeRaw, [System.Globalization.CultureInfo]::InvariantCulture)).ToLocalTime().ToString('o')
    } else {
        [DateTimeOffset]::Now.ToString('o')
    }

    $data = @{}
    if ($doc.Event.EventData -and $doc.Event.EventData.Data) {
        foreach ($node in $doc.Event.EventData.Data) {
            if ($node.Name) {
                $data[$node.Name] = [string]$node.'#text'
            }
        }
    }

    $category = 'other'
    $authMethod = 'unknown'
    $username = ''
    $domain = ''
    $logonType = ''
    $status = ''
    $subStatus = ''
    $reason = ''
    $sourceIp = ''
    $processName = ''
    $lockoutCounter = $null

    switch ($channel) {
        'Security' {
            $rawUser = if ($data.ContainsKey('TargetUserName')) { $data['TargetUserName'].Trim() } else { '' }
            $rawDomain = if ($data.ContainsKey('TargetDomainName')) { $data['TargetDomainName'].Trim() } else { '' }
            $username = if ($rawUser -and $rawUser -ne '-') { $rawUser } else { '' }
            $domain = if ($rawDomain -and $rawDomain -ne '-') { $rawDomain } else { '' }
            $logonType = if ($data.ContainsKey('LogonType')) { Resolve-LogonType $data['LogonType'] } else { '' }
            $sourceIp = if ($data.ContainsKey('IpAddress') -and $data['IpAddress'] -notin @('-', '::1', '127.0.0.1')) { $data['IpAddress'] } else { '' }
            $rawProc = if ($data.ContainsKey('ProcessName')) { $data['ProcessName'].Trim() } else { '' }
            $processName = if ($rawProc -and $rawProc -ne '-') { $rawProc } else { '' }
            $authMethod = if ($data.ContainsKey('AuthenticationPackageName')) { $data['AuthenticationPackageName'] } else { 'Security' }

            switch ($eventId) {
                4625 {
                    $category = 'failed_login'
                    $status = if ($data.ContainsKey('Status')) { $data['Status'] } else { '' }
                    $subStatus = if ($data.ContainsKey('SubStatus')) { $data['SubStatus'] } else { '' }
                    $subReason = Resolve-NtStatus $subStatus
                    $mainReason = Resolve-NtStatus $status
                    $reason = if ($subReason -and $subReason -ne 'None') { $subReason } else { $mainReason }
                }
                4624 {
                    $category = 'login_success'
                    $reason = "Logon ($logonType)"
                }
                4800 {
                    $category = 'lock'
                    $reason = 'Workstation locked'
                }
                4801 {
                    $category = 'login_success'
                    $logonType = 'Unlock'
                    $reason = 'Workstation unlocked'
                }
            }
        }
        'Microsoft-Windows-HelloForBusiness/Operational' {
            $authMethod = 'Windows Hello'
            # Windows 11 HelloForBusiness often logs UserName=SYSTEM even for interactive user PIN attempts.
            $rawUser = if ($data.ContainsKey('UserName')) { $data['UserName'] } else { '' }
            $username = if ($rawUser -eq 'SYSTEM') { 'WindowsHelloUser (reported as SYSTEM)' } else { $rawUser }

            switch ($eventId) {
                7001 {
                    $category = 'failed_login'
                    $status = if ($data.ContainsKey('AuthenticationErrorStatus')) { $data['AuthenticationErrorStatus'] } else { '' }
                    $subStatus = if ($data.ContainsKey('AuthenticationErrorSubStatus')) { $data['AuthenticationErrorSubStatus'] } else { '' }
                    if ($data.ContainsKey('SoftwareLockoutCounter') -and $data['SoftwareLockoutCounter'] -match '^\d+$') {
                        $lockoutCounter = [int]$data['SoftwareLockoutCounter']
                    }
                    $subReason = Resolve-NtStatus $subStatus
                    $mainReason = Resolve-NtStatus $status
                    $reason = if ($subReason -and $subReason -ne 'None') { $subReason } else { $mainReason }
                }
                5001 {
                    $category = 'login_success'
                    $logonType = 'Windows Hello'
                    $reason = 'Windows Hello sign-in'
                }
            }
        }
        'Microsoft-Windows-Biometrics/Operational' {
            $authMethod = 'Biometrics'
            $username = if ($data.ContainsKey('Username')) { $data['Username'] } else { '' }
            if ($eventId -eq 1605) {
                $category = 'login_success'
                $logonType = 'Biometrics'
                $reason = 'Biometric authorization succeeded'
            }
        }
    }

    $displayUser = if ($domain -and $username -and $username -notlike '*\*') {
        "$domain\$username"
    } else {
        $username
    }

    return [pscustomobject]@{
        timestamp       = $timestamp
        computer        = $computer
        channel         = $channel
        eventId         = $eventId
        eventRecordId   = $recordId
        category        = $category
        authMethod      = $authMethod
        username        = $displayUser
        logonType       = $logonType
        status          = $status
        subStatus       = $subStatus
        reason          = $reason
        sourceIp        = $sourceIp
        processName     = $processName
        lockoutCounter  = $lockoutCounter
    }
}

function Test-ShouldIgnoreLoginEvent {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Event
    )

    if ($Event.channel -eq 'Security' -and $Event.eventId -in @(4624, 4625)) {
        $interactiveLogonTypes = @('Interactive', 'Unlock', 'RemoteInteractive (RDP)', 'CachedInteractive')
        if ($Event.logonType -notin $interactiveLogonTypes) {
            return $true
        }
        if ($Event.eventId -eq 4625 -and ([string]::IsNullOrWhiteSpace($Event.username) -or $Event.username -in @('-', '-\-'))) {
            return $true
        }
    }
    return $false
}

function Invoke-WithWatchLock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$ScriptBlock,
        [int]$TimeoutMs = 15000,
        [string]$MutexName = 'Global\WinLoginWatchLock'
    )

    $mutex = $null
    $acquired = $false
    try {
        try {
            $mutex = New-Object System.Threading.Mutex($false, $MutexName)
        } catch [System.UnauthorizedAccessException] {
            # Non-admin Session 1 process fallback when Global\ mutex is owned by SYSTEM
            $localName = $MutexName -replace '^Global\\', 'Local\'
            $mutex = New-Object System.Threading.Mutex($false, $localName)
        }

        try {
            $acquired = $mutex.WaitOne($TimeoutMs)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }

        if (-not $acquired) {
            throw "Timed out waiting for mutex '$MutexName' after ${TimeoutMs}ms."
        }

        return & $ScriptBlock
    } finally {
        if ($acquired -and $mutex) {
            try { $mutex.ReleaseMutex() } catch { Write-Verbose $_.Exception.Message }
        }
        if ($mutex) {
            $mutex.Dispose()
        }
    }
}

function Get-RecentAuditEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogPath,
        [int]$Tail = 100
    )

    if (-not (Test-Path -LiteralPath $LogPath)) {
        return @()
    }

    $lines = Get-Content -LiteralPath $LogPath -Tail $Tail -ErrorAction SilentlyContinue
    $entries = @()
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $entries += ($line | ConvertFrom-Json)
        } catch {
            Write-Verbose "Skipping malformed JSONL line: $($_.Exception.Message)"
        }
    }
    return $entries
}

function Test-IsDuplicateEvent {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Candidate,
        [Parameter(Mandatory = $false)]
        [object[]]$RecentEntries = @(),
        [int]$WindowSeconds = 3
    )

    if (-not $RecentEntries -or $RecentEntries.Count -eq 0 -or $WindowSeconds -le 0) {
        return $false
    }

    $candTime = [DateTimeOffset]::Parse($Candidate.timestamp, [System.Globalization.CultureInfo]::InvariantCulture)

    foreach ($entry in $RecentEntries) {
        if ($entry.channel -eq $Candidate.channel -and $entry.eventRecordId -eq $Candidate.eventRecordId) {
            return $true
        }
        if ($entry.category -ne $Candidate.category) {
            continue
        }
        try {
            $entryTime = [DateTimeOffset]::Parse($entry.timestamp, [System.Globalization.CultureInfo]::InvariantCulture)
            $delta = [Math]::Abs(($candTime - $entryTime).TotalSeconds)
            if ($delta -le $WindowSeconds) {
                return $true
            }
        } catch {
            continue
        }
    }
    return $false
}

function Get-RecentFailureCount {
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $false)]
        [object[]]$RecentEntries = @(),
        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$ReferenceTime,
        [int]$WindowMinutes = 5
    )

    $count = 0
    foreach ($entry in $RecentEntries) {
        if ($entry.category -ne 'failed_login') { continue }
        try {
            $entryTime = [DateTimeOffset]::Parse($entry.timestamp, [System.Globalization.CultureInfo]::InvariantCulture)
            $ageMin = ($ReferenceTime - $entryTime).TotalMinutes
            if ($ageMin -ge 0 -and $ageMin -le $WindowMinutes) {
                $count++
            }
        } catch {
            continue
        }
    }
    return $count
}

function Get-CurrentWifiSsid {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try {
        $output = & netsh wlan show interfaces 2>$null
        foreach ($line in $output) {
            if ($line -match '^\s*SSID\s*:\s*(.+)$') {
                return $Matches[1].Trim()
            }
        }
    } catch {
        Write-Verbose "Wi-Fi SSID lookup failed: $($_.Exception.Message)"
    }
    return ''
}

function Write-LoginAuditEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$LogPath,
        [Parameter(Mandatory = $true)]
        [pscustomobject]$Entry
    )

    $dir = Split-Path -Parent $LogPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $json = $Entry | ConvertTo-Json -Compress -Depth 6
    [System.IO.File]::AppendAllText($LogPath, $json + [Environment]::NewLine, [System.Text.Encoding]::UTF8)
}

function Invoke-RetentionPrune {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PhotosDir,
        [int]$RetentionDays = 90,
        [int]$MaxPhotoStorageMB = 500
    )

    if (-not (Test-Path -LiteralPath $PhotosDir)) {
        return
    }

    $cutoff = (Get-Date).AddDays(-$RetentionDays)
    $files = @(Get-ChildItem -LiteralPath $PhotosDir -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)

    foreach ($f in $files) {
        if ($f.LastWriteTime -lt $cutoff) {
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
        }
    }

    $remaining = @(Get-ChildItem -LiteralPath $PhotosDir -Recurse -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
    $maxBytes = [int64]$MaxPhotoStorageMB * 1MB
    $totalBytes = ($remaining | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $totalBytes) { $totalBytes = 0 }

    foreach ($f in $remaining) {
        if ($totalBytes -le $maxBytes) { break }
        $totalBytes -= $f.Length
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
}

function Protect-WatchSecret {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PlainText
    )

    Add-Type -AssemblyName System.Security
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($PlainText)
    $protected = [System.Security.Cryptography.ProtectedData]::Protect(
        $bytes,
        $script:DpapiEntropy,
        [System.Security.Cryptography.DataProtectionScope]::LocalMachine
    )
    return [Convert]::ToBase64String($protected)
}

function Unprotect-WatchSecret {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProtectedBase64
    )

    Add-Type -AssemblyName System.Security
    $protected = [Convert]::FromBase64String($ProtectedBase64)
    $bytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $protected,
        $script:DpapiEntropy,
        [System.Security.Cryptography.DataProtectionScope]::LocalMachine
    )
    return [System.Text.Encoding]::UTF8.GetString($bytes)
}

function Get-WatchConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ConfigPath
    )

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw "Config file not found: $ConfigPath"
    }
    return (Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-WatchSecret {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SecretsPath
    )

    if (-not (Test-Path -LiteralPath $SecretsPath)) {
        return [pscustomobject]@{}
    }
    $cipher = (Get-Content -LiteralPath $SecretsPath -Raw -Encoding UTF8).Trim()
    if ([string]::IsNullOrWhiteSpace($cipher)) {
        return [pscustomobject]@{}
    }
    $plain = Unprotect-WatchSecret -ProtectedBase64 $cipher
    return ($plain | ConvertFrom-Json)
}
