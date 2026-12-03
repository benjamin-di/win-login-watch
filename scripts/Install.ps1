#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [string]$DataDir = 'C:\ProgramData\win-login-watch',
    [string]$FfmpegPath = '',
    [switch]$InstallFfmpeg,
    [switch]$EnableSuccessCapture,
    [switch]$LogLockEvents,
    [switch]$SkipUserCaptureTask
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$srcDir = Join-Path $repoRoot 'src'
$installSrcDir = Join-Path $DataDir 'src'
$photosDir = Join-Path $DataDir 'photos'
$userPhotosDir = Join-Path $DataDir 'user-photos'
$binDir = Join-Path $DataDir 'bin'
$configPath = Join-Path $DataDir 'config.json'

Write-Host '[1/6] Enabling Windows Security audit policies (language-independent GUIDs)...' -ForegroundColor Cyan
# Logon, Credential Validation, Other Logon/Logoff Events
& auditpol /set /subcategory:"{0CCE9215-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable | Out-Null
& auditpol /set /subcategory:"{0CCE923F-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable | Out-Null
& auditpol /set /subcategory:"{0CCE921C-69AE-11D9-BED3-505054503030}" /success:enable /failure:enable | Out-Null

Write-Host "[2/6] Creating hardened data directory at $DataDir..." -ForegroundColor Cyan
foreach ($dir in @($DataDir, $installSrcDir, $photosDir, $userPhotosDir, $binDir)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

# Copy scripts into ProgramData so SYSTEM never depends on a user-profile repo path
Copy-Item -Path (Join-Path $srcDir '*.ps1') -Destination $installSrcDir -Force
# Clear Mark-of-the-Web (Zone.Identifier) for users who downloaded the GitHub ZIP
Get-ChildItem -LiteralPath $installSrcDir -Filter '*.ps1' | Unblock-File -ErrorAction SilentlyContinue

# Harden root DataDir: SYSTEM + Administrators only, disable inheritance
$acl = New-Object System.Security.AccessControl.DirectorySecurity
$acl.SetAccessRuleProtection($true, $false)
$ruleSystem = New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\SYSTEM', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
$ruleAdmin = New-Object System.Security.AccessControl.FileSystemAccessRule('BUILTIN\Administrators', 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
$acl.AddAccessRule($ruleSystem)
$acl.AddAccessRule($ruleAdmin)
Set-Acl -LiteralPath $DataDir -AclObject $acl

# Allow Authenticated Users read-only access to src, bin, config.json and write-only drop-box to user-photos for Session 1 capture
if (-not $SkipUserCaptureTask) {
    $readRule = New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\Authenticated Users', 'ReadAndExecute', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
    foreach ($roDir in @($installSrcDir, $binDir)) {
        $dAcl = Get-Acl -LiteralPath $roDir
        $dAcl.AddAccessRule($readRule)
        Set-Acl -LiteralPath $roDir -AclObject $dAcl
    }
    $upAcl = Get-Acl -LiteralPath $userPhotosDir
    $upRule = New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\Authenticated Users', 'Modify', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
    $upAcl.AddAccessRule($upRule)
    Set-Acl -LiteralPath $userPhotosDir -AclObject $upAcl
}

Write-Host '[3/6] Resolving ffmpeg...' -ForegroundColor Cyan
if ($InstallFfmpeg -and -not $FfmpegPath) {
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        Write-Host 'Installing Gyan.FFmpeg.Essentials via winget (visible output)...'
        & winget install --id Gyan.FFmpeg.Essentials -e --accept-source-agreements --accept-package-agreements --disable-interactivity
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "winget exited with code $LASTEXITCODE; continuing without automatic ffmpeg install."
        }
    } else {
        Write-Warning 'winget not found; skipping automatic ffmpeg install.'
    }
}

if (-not $FfmpegPath) {
    $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if ($cmd) {
        $FfmpegPath = $cmd.Source
    } else {
        $wingetFfmpeg = Get-ChildItem -Path "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Filter 'ffmpeg.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($wingetFfmpeg) { $FfmpegPath = $wingetFfmpeg.FullName }
    }
}

$pinnedFfmpeg = ''
if ($FfmpegPath -and (Test-Path -LiteralPath $FfmpegPath)) {
    # Copy ffmpeg.exe into ProgramData\bin so SYSTEM always has reliable access regardless of user PATH
    $pinnedFfmpeg = Join-Path $binDir 'ffmpeg.exe'
    Copy-Item -LiteralPath $FfmpegPath -Destination $pinnedFfmpeg -Force
    Write-Host "Pinned ffmpeg to $pinnedFfmpeg" -ForegroundColor Green
} else {
    Write-Warning 'ffmpeg not found. Event logging and alerts will still work; camera capture will report no_ffmpeg until camera.ffmpegPath is set.'
}

Write-Host '[4/6] Writing config.json...' -ForegroundColor Cyan
if (Test-Path -LiteralPath $configPath) {
    $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($pinnedFfmpeg) { $cfg.camera.ffmpegPath = $pinnedFfmpeg }
} else {
    $cfg = Get-Content -LiteralPath (Join-Path $repoRoot 'config.example.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $cfg.dataDir = $DataDir
    $cfg.camera.ffmpegPath = $pinnedFfmpeg
    $cfg.camera.captureOnSuccessLogin = [bool]$EnableSuccessCapture
    $cfg.logLockEvents = [bool]$LogLockEvents
}
$cfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $configPath -Encoding UTF8

if (-not $SkipUserCaptureTask) {
    $cfgAcl = Get-Acl -LiteralPath $configPath
    $cfgRead = New-Object System.Security.AccessControl.FileSystemAccessRule('NT AUTHORITY\Authenticated Users', 'Read', 'Allow')
    $cfgAcl.AddAccessRule($cfgRead)
    Set-Acl -LiteralPath $configPath -AclObject $cfgAcl
}

Write-Host '[5/6] Registering Scheduled Task: \WinLoginWatch\SystemAudit (SYSTEM)...' -ForegroundColor Cyan
$handlerPath = Join-Path $installSrcDir 'Handle-LoginEvent.ps1'

$unlockSelect = if ($LogLockEvents) {
    "*[System[(EventID=4800 or EventID=4801)]]"
} else {
    "*[System[(EventID=4801)]]"
}
$logonSelect = "*[System[(EventID=4624 or EventID=4625)]] and *[EventData[(Data[@Name='LogonType']='2' or Data[@Name='LogonType']='7' or Data[@Name='LogonType']='10' or Data[@Name='LogonType']='11')]]"
$suppressPlaceholder4625 = "*[System[(EventID=4625)]] and *[EventData[(Data[@Name='TargetUserName']='-' or Data[@Name='TargetUserName']='')]]"

$systemSubXml = @"
<QueryList>
  <Query Id="0" Path="Security">
    <Select Path="Security">$logonSelect</Select>
    <Select Path="Security">$unlockSelect</Select>
    <Suppress Path="Security">$suppressPlaceholder4625</Suppress>
  </Query>
  <Query Id="1" Path="Microsoft-Windows-HelloForBusiness/Operational">
    <Select Path="Microsoft-Windows-HelloForBusiness/Operational">*[System[(EventID=7001 or EventID=5001)]]</Select>
  </Query>
  <Query Id="2" Path="Microsoft-Windows-Biometrics/Operational">
    <Select Path="Microsoft-Windows-Biometrics/Operational">*[System[(EventID=1605)]]</Select>
  </Query>
</QueryList>
"@

$escapedSystemSub = [System.Security.SecurityElement]::Escape($systemSubXml)
$systemTaskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>win-login-watch: Audits logins, unlocks, and failed password/Windows Hello PIN attempts.</Description>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>$escapedSystemSub</Subscription>
      <ValueQueries>
        <Value name="Channel">Event/System/Channel</Value>
        <Value name="EventID">Event/System/EventID</Value>
        <Value name="EventRecordID">Event/System/EventRecordID</Value>
      </ValueQueries>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>S-1-5-18</UserId>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>false</StartWhenAvailable>
    <ExecutionTimeLimit>PT1M</ExecutionTimeLimit>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>powershell.exe</Command>
      <Arguments>-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$handlerPath" -Mode SystemAudit -Channel "`$(Channel)" -EventId "`$(EventID)" -EventRecordId "`$(EventRecordID)" -ConfigPath "$configPath"</Arguments>
    </Exec>
  </Actions>
</Task>
"@

Register-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName 'SystemAudit' -Xml $systemTaskXml -Force | Out-Null

if (-not $SkipUserCaptureTask) {
    Write-Host '[6/6] Registering Scheduled Task: \WinLoginWatch\UserCapture (Interactive Session 1)...' -ForegroundColor Cyan
    $userSubXml = @"
<QueryList>
  <Query Id="0" Path="Microsoft-Windows-HelloForBusiness/Operational">
    <Select Path="Microsoft-Windows-HelloForBusiness/Operational">*[System[(EventID=7001)]]</Select>
  </Query>
</QueryList>
"@
    $escapedUserSub = [System.Security.SecurityElement]::Escape($userSubXml)
    $userTaskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>win-login-watch: Session 1 webcam capture on failed Windows Hello PIN while screen is locked.</Description>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>$escapedUserSub</Subscription>
      <ValueQueries>
        <Value name="Channel">Event/System/Channel</Value>
        <Value name="EventID">Event/System/EventID</Value>
        <Value name="EventRecordID">Event/System/EventRecordID</Value>
      </ValueQueries>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <GroupId>S-1-5-32-545</GroupId>
      <RunLevel>LeastPrivilege</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>Parallel</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <ExecutionTimeLimit>PT30S</ExecutionTimeLimit>
    <Enabled>true</Enabled>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>powershell.exe</Command>
      <Arguments>-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$handlerPath" -Mode UserCapture -Channel "`$(Channel)" -EventId "`$(EventID)" -EventRecordId "`$(EventRecordID)" -ConfigPath "$configPath"</Arguments>
    </Exec>
  </Actions>
</Task>
"@
    Register-ScheduledTask -TaskPath '\WinLoginWatch\' -TaskName 'UserCapture' -Xml $userTaskXml -Force | Out-Null
} else {
    Write-Host '[6/6] Skipped UserCapture task (-SkipUserCaptureTask).' -ForegroundColor Yellow
}

Write-Host "`nInstalled win-login-watch successfully." -ForegroundColor Green
Write-Host "  Config: $configPath"
Write-Host "  Logs:   $(Join-Path $DataDir 'events.jsonl')"
Write-Host "  Next:   Run .\scripts\Test-Capture.ps1 to verify camera capture, or .\scripts\Set-Secrets.ps1 to enable alerts."
