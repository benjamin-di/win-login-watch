#Requires -Version 5.1

Describe 'Show-Log saved events' {
    BeforeAll {
        $logPath = Join-Path $TestDrive 'events.jsonl'
        $photo = Join-Path $TestDrive 'frame.jpg'
        $entry = [ordered]@{
            timestamp = '2026-01-01T12:34:56Z'
            category = 'failed_login'
            eventId = 4625
            authMethod = 'Password'
            username = 'synthetic-account-with-a-long-display-name'
            reason = 'The password entered for this account was incorrect'
            failureStreak = 2
            cameraStatus = 'captured'
            photoPath = $photo
        }
        $entry | ConvertTo-Json -Compress | Set-Content -LiteralPath $logPath -Encoding UTF8
    }

    It 'keeps camera status and the photo filename visible in an 80-column table' {
        $table = & (Join-Path $PSScriptRoot '../scripts/Show-Log.ps1') -LogPath $logPath | Out-String -Width 80
        $table | Should -Match '\bcaptured\b'
        $table | Should -Match '\bframe\.jpg\b'
        $table | Should -Not -Match ([regex]::Escape($TestDrive))
    }

    It 'keeps full field values available in detailed output' {
        $details = & (Join-Path $PSScriptRoot '../scripts/Show-Log.ps1') -LogPath $logPath -Detailed | Out-String -Width 512
        $details | Should -Match ([regex]::Escape($entry.username))
        $details | Should -Match ([regex]::Escape($photo))
        $details | Should -Match ([regex]::Escape($entry.reason))
    }
}
