#Requires -Version 5.1

BeforeAll {
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSCommandPath)
    . (Join-Path $repoRoot 'src\Common.ps1')
    . (Join-Path $repoRoot 'src\Capture-Webcam.ps1')
    . (Join-Path $repoRoot 'src\Send-Alert.ps1')
    . (Join-Path $repoRoot 'src\Report.ps1')
}

Describe 'ConvertFrom-LoginEventXml' {
    It 'parses Security 4625 failed password event' {
        $xml = @"
<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'>
  <System>
    <EventID>4625</EventID>
    <TimeCreated SystemTime='2026-12-01T11:05:50.0000000Z'/>
    <EventRecordID>101</EventRecordID>
    <Channel>Security</Channel>
    <Computer>TESTPC</Computer>
  </System>
  <EventData>
    <Data Name='TargetUserName'>alice</Data>
    <Data Name='TargetDomainName'>TESTPC</Data>
    <Data Name='LogonType'>2</Data>
    <Data Name='Status'>0xc000006d</Data>
    <Data Name='SubStatus'>0xc000006a</Data>
    <Data Name='AuthenticationPackageName'>Negotiate</Data>
    <Data Name='IpAddress'>-</Data>
  </EventData>
</Event>
"@
        $res = ConvertFrom-LoginEventXml -EventXml $xml
        $res.category | Should -Be 'failed_login'
        $res.eventId | Should -Be 4625
        $res.username | Should -Be 'TESTPC\alice'
        $res.logonType | Should -Be 'Interactive'
        $res.reason | Should -Be 'Wrong password'
        $res.sourceIp | Should -Be ''
        $res.processName | Should -Be ''
        Test-ShouldIgnoreLoginEvent -Event $res | Should -BeFalse
    }

    It 'normalizes placeholder user/domain and ignores non-interactive or anonymous Security 4625 events' {
        $anonXml = @"
<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'>
  <System>
    <EventID>4625</EventID>
    <TimeCreated SystemTime='2026-12-03T04:04:24.9058646Z'/>
    <EventRecordID>4428544</EventRecordID>
    <Channel>Security</Channel>
    <Computer>LaptopBD</Computer>
  </System>
  <EventData>
    <Data Name='TargetUserName'>-</Data>
    <Data Name='TargetDomainName'>-</Data>
    <Data Name='LogonType'>2</Data>
    <Data Name='Status'>0xc000006d</Data>
    <Data Name='SubStatus'>0xc000006a</Data>
    <Data Name='AuthenticationPackageName'>Negotiate</Data>
    <Data Name='ProcessName'>C:\Windows\System32\svchost.exe</Data>
    <Data Name='IpAddress'>-</Data>
  </EventData>
</Event>
"@
        $anon = ConvertFrom-LoginEventXml -EventXml $anonXml
        $anon.username | Should -Be ''
        $anon.processName | Should -Be 'C:\Windows\System32\svchost.exe'
        Test-ShouldIgnoreLoginEvent -Event $anon | Should -BeTrue

        $netXml = $anonXml.Replace("<Data Name='TargetUserName'>-</Data>", "<Data Name='TargetUserName'>benja</Data>").Replace("<Data Name='LogonType'>2</Data>", "<Data Name='LogonType'>3</Data>")
        $net = ConvertFrom-LoginEventXml -EventXml $netXml
        $net.username | Should -Be 'benja'
        $net.logonType | Should -Be 'Network'
        Test-ShouldIgnoreLoginEvent -Event $net | Should -BeTrue
    }

    It 'parses Windows Hello 7001 failed PIN event and annotates SYSTEM quirk' {
        $xml = @"
<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'>
  <System>
    <EventID>7001</EventID>
    <TimeCreated SystemTime='2026-12-01T11:05:50.0180567Z'/>
    <EventRecordID>5581</EventRecordID>
    <Channel>Microsoft-Windows-HelloForBusiness/Operational</Channel>
    <Computer>LaptopBD</Computer>
  </System>
  <EventData>
    <Data Name='UserName'>SYSTEM</Data>
    <Data Name='UserSid'>S-1-5-18</Data>
    <Data Name='SoftwareLockoutCounter'>2</Data>
    <Data Name='AuthenticationErrorStatus'>0xc000006d</Data>
    <Data Name='AuthenticationErrorSubStatus'>0xc0000380</Data>
  </EventData>
</Event>
"@
        $res = ConvertFrom-LoginEventXml -EventXml $xml
        $res.category | Should -Be 'failed_login'
        $res.authMethod | Should -Be 'Windows Hello'
        $res.username | Should -Be 'WindowsHelloUser (reported as SYSTEM)'
        $res.reason | Should -Be 'Invalid Windows Hello PIN / gesture'
        $res.lockoutCounter | Should -Be 2
    }

    It 'parses Biometrics 1605 success event' {
        $xml = @"
<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'>
  <System>
    <EventID>1605</EventID>
    <TimeCreated SystemTime='2026-12-01T11:28:11.3682565Z'/>
    <EventRecordID>21226</EventRecordID>
    <Channel>Microsoft-Windows-Biometrics/Operational</Channel>
    <Computer>LaptopBD</Computer>
  </System>
  <EventData>
    <Data Name='SID'>S-1-5-21-1234-1001</Data>
    <Data Name='Username'>LaptopBD\benja</Data>
  </EventData>
</Event>
"@
        $res = ConvertFrom-LoginEventXml -EventXml $xml
        $res.category | Should -Be 'login_success'
        $res.authMethod | Should -Be 'Biometrics'
        $res.username | Should -Be 'LaptopBD\benja'
    }
}

Describe 'Deduplication and failure streaks' {
    It 'deduplicates same-category events within the dedupe window' {
        $existing = @(
            [pscustomobject]@{
                timestamp     = '2026-12-01T19:05:52.0000000+08:00'
                channel       = 'Microsoft-Windows-HelloForBusiness/Operational'
                eventRecordId = 5584
                category      = 'login_success'
            }
        )
        $cand = [pscustomobject]@{
            timestamp     = '2026-12-01T19:05:53.2000000+08:00'
            channel       = 'Security'
            eventRecordId = 9001
            category      = 'login_success'
        }
        Test-IsDuplicateEvent -Candidate $cand -RecentEntries $existing -WindowSeconds 3 | Should -BeTrue
    }

    It 'does not deduplicate different categories within the window' {
        $existing = @(
            [pscustomobject]@{
                timestamp     = '2026-12-01T19:05:50.0000000+08:00'
                channel       = 'Microsoft-Windows-HelloForBusiness/Operational'
                eventRecordId = 5581
                category      = 'failed_login'
            }
        )
        $cand = [pscustomobject]@{
            timestamp     = '2026-12-01T19:05:52.0000000+08:00'
            channel       = 'Microsoft-Windows-HelloForBusiness/Operational'
            eventRecordId = 5584
            category      = 'login_success'
        }
        Test-IsDuplicateEvent -Candidate $cand -RecentEntries $existing -WindowSeconds 3 | Should -BeFalse
    }

    It 'counts recent failures within the streak window' {
        $now = [DateTimeOffset]::Parse('2026-12-01T19:10:00+08:00')
        $entries = @(
            [pscustomobject]@{ timestamp = '2026-12-01T19:01:00+08:00'; category = 'failed_login' },
            [pscustomobject]@{ timestamp = '2026-12-01T19:07:00+08:00'; category = 'failed_login' },
            [pscustomobject]@{ timestamp = '2026-12-01T19:09:00+08:00'; category = 'failed_login' },
            [pscustomobject]@{ timestamp = '2026-12-01T19:09:30+08:00'; category = 'login_success' }
        )
        Get-RecentFailureCount -RecentEntries $entries -ReferenceTime $now -WindowMinutes 5 | Should -Be 2
    }
}

Describe 'Camera selection and black-frame detection' {
    It 'skips IR and virtual cameras and respects preference order' {
        $devices = @('Integrated IR Camera', 'OBS Virtual Camera', 'Integrated Camera', 'Dell Webcam WB726')
        $selected = Select-PreferredCamera -AvailableDevices $devices -PreferredCameras @('Dell Webcam WB726', 'Integrated Camera')
        $selected | Should -Be 'Dell Webcam WB726'
    }

    It 'returns ordered camera list with preferences first and fallbacks after' {
        $devices = @('Integrated IR Camera', 'Integrated Camera', 'Dell Webcam WB726')
        $ordered = Get-OrderedCameraList -AvailableDevices $devices -PreferredCameras @('Dell Webcam WB726')
        $ordered | Should -Be @('Dell Webcam WB726', 'Integrated Camera')
    }

    It 'falls back to first non-ignored camera when no preference matches' {
        $devices = @('Integrated IR Camera', 'Integrated Camera')
        $selected = Select-PreferredCamera -AvailableDevices $devices -PreferredCameras @('Logitech Brio')
        $selected | Should -Be 'Integrated Camera'
    }

    It 'detects black vs bright synthetic JPEG frames' {
        Add-Type -AssemblyName System.Drawing
        $blackPath = Join-Path $TestDrive 'black.jpg'
        $brightPath = Join-Path $TestDrive 'bright.jpg'

        $b1 = New-Object System.Drawing.Bitmap(32, 32)
        $g1 = [System.Drawing.Graphics]::FromImage($b1)
        $g1.Clear([System.Drawing.Color]::Black)
        $b1.Save($blackPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        $g1.Dispose(); $b1.Dispose()

        $b2 = New-Object System.Drawing.Bitmap(32, 32)
        $g2 = [System.Drawing.Graphics]::FromImage($b2)
        $g2.Clear([System.Drawing.Color]::White)
        $b2.Save($brightPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        $g2.Dispose(); $b2.Dispose()

        Test-IsBlackFrame -ImagePath $blackPath | Should -BeTrue
        Test-IsBlackFrame -ImagePath $brightPath | Should -BeFalse
    }
}

Describe 'DPAPI secret protection and retention pruning' {
    It 'round-trips secrets via DPAPI LocalMachine' {
        $secret = '{"telegramBotToken":"123:abc"}'
        $enc = Protect-WatchSecret -PlainText $secret
        $enc | Should -Not -Be $secret
        Unprotect-WatchSecret -ProtectedBase64 $enc | Should -Be $secret
    }

    It 'prunes photos older than retentionDays' {
        $photos = Join-Path $TestDrive 'photos'
        New-Item -ItemType Directory -Path $photos -Force | Out-Null
        $oldFile = Join-Path $photos 'old.jpg'
        $newFile = Join-Path $photos 'new.jpg'
        Set-Content -LiteralPath $oldFile -Value 'old'
        Set-Content -LiteralPath $newFile -Value 'new'
        (Get-Item -LiteralPath $oldFile).LastWriteTime = (Get-Date).AddDays(-120)

        Invoke-RetentionPrune -PhotosDir $photos -RetentionDays 90 -MaxPhotoStorageMB 500
        Test-Path -LiteralPath $oldFile | Should -BeFalse
        Test-Path -LiteralPath $newFile | Should -BeTrue
    }
}

Describe 'Email alert formatting' {
    It 'formats failed login subject and HTML with escaped fields and failure streak' {
        $entry = [pscustomobject]@{
            timestamp      = '2026-12-01T22:49:40+08:00'
            computer       = 'LaptopBD'
            channel        = 'Microsoft-Windows-HelloForBusiness/Operational'
            eventId        = 7001
            eventRecordId  = 5592
            category       = 'failed_login'
            authMethod     = 'Windows Hello'
            username       = 'LaptopBD\<test>'
            reason         = 'Invalid Windows Hello PIN / gesture'
            status         = '0xc000006d'
            subStatus      = '0xc0000380'
            sourceIp       = ''
            lockoutCounter = 1
            failureStreak  = 2
            wifiSsid       = 'BD Wifi 5G'
            cameraStatus   = 'captured'
            cameraName     = 'Dell Webcam WB726'
            photoPath      = 'C:\ProgramData\win-login-watch\photos\2026-12\snap.jpg'
        }

        $subj = Format-AlertEmailSubject -Entry $entry
        $subj | Should -Match '\[SECURITY ALERT\]'
        $subj | Should -Match 'Attempt #2'

        $html = Format-AlertEmailHtml -Entry $entry -InlinePhotoCid 'webcam-photo'
        $html | Should -Match '#b91c1c'
        $html | Should -Match '&lt;test&gt;'
        $html | Should -Match 'BD Wifi 5G'
        $html | Should -Match 'snap\.jpg'
        $html | Should -Match '2 in last 5 min'
        $html | Should -Match 'src="cid:webcam-photo"'
    }

    It 'includes Logon Type and Process in email HTML and text when present' {
        $entry = [pscustomobject]@{
            timestamp      = '2026-12-03T12:04:24+08:00'
            computer       = 'LaptopBD'
            channel        = 'Security'
            eventId        = 4625
            eventRecordId  = 4428544
            category       = 'failed_login'
            authMethod     = 'Negotiate'
            username       = 'LaptopBD\benja'
            logonType      = 'Interactive'
            processName    = 'C:\Windows\System32\winlogon.exe'
            reason         = 'Wrong password'
            status         = '0xc000006d'
            subStatus      = '0xc000006a'
            sourceIp       = ''
            lockoutCounter = $null
            failureStreak  = 1
            wifiSsid       = 'BD Wifi 5G'
            cameraStatus   = 'captured'
            cameraName     = 'Dell Webcam WB726'
            photoPath      = ''
        }

        $html = Format-AlertEmailHtml -Entry $entry
        $html | Should -Match 'Logon Type'
        $html | Should -Match 'Interactive'
        $html | Should -Match 'winlogon\.exe'

        $txt = Format-AlertMessage -Entry $entry
        $txt | Should -Match 'Logon Type: Interactive'
        $txt | Should -Match 'Process: C:\\Windows\\System32\\winlogon\.exe'
    }
}

Describe 'Visual HTML report and thumbnailer' {
    It 'downscales a JPEG thumbnail and embeds escaped entries in HTML report' {
        Add-Type -AssemblyName System.Drawing
        $imgPath = Join-Path $TestDrive 'wide.jpg'
        $bmp = New-Object System.Drawing.Bitmap(800, 400)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.Clear([System.Drawing.Color]::SteelBlue)
        $bmp.Save($imgPath, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        $g.Dispose(); $bmp.Dispose()

        $b64 = ConvertTo-ThumbnailBase64 -ImagePath $imgPath -MaxWidth 320
        $b64 | Should -Not -BeNullOrEmpty

        $bytes = [Convert]::FromBase64String($b64)
        $ms = New-Object System.IO.MemoryStream(, $bytes)
        $thumb = New-Object System.Drawing.Bitmap($ms)
        $thumb.Width | Should -Be 320
        $thumb.Height | Should -Be 160
        $thumb.Dispose(); $ms.Dispose()

        $entries = @(
            [pscustomobject]@{
                timestamp    = '2026-12-01T22:49:40+08:00'
                category     = 'failed_login'
                eventId      = 7001
                authMethod   = 'Windows Hello'
                username     = 'PC\<intruder>'
                reason       = 'Invalid Windows Hello PIN'
                wifiSsid     = 'CafeWiFi'
                cameraStatus = 'captured'
                cameraName   = 'Webcam'
                photoPath    = $imgPath
            }
        )

        $report = Format-LoginWatchHtmlReport -Entries $entries -MaxWidth 320
        $report | Should -Match 'data:image/jpeg;base64,'
        $report | Should -Match '&lt;intruder&gt;'
        $report | Should -Match 'FAILED LOGIN'
        $report | Should -Match 'CafeWiFi'
    }
}
