#Requires -Version 5.1
Set-StrictMode -Version Latest

function Get-DirectShowVideoDevice {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FfmpegPath
    )

    if (-not (Test-Path -LiteralPath $FfmpegPath)) {
        return @()
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FfmpegPath
    $psi.Arguments = '-hide_banner -list_devices true -f dshow -i dummy'
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit(5000) | Out-Null

    $devices = @()
    $inVideoSection = $false
    foreach ($line in ($stderr -split "`r?`n")) {
        if ($line -match 'DirectShow video devices') {
            $inVideoSection = $true
            continue
        }
        if ($line -match 'DirectShow audio devices') {
            $inVideoSection = $false
            continue
        }
        # Newer ffmpeg prints "(video)" on each device line; older ffmpeg uses section headers.
        if ($line -match '"([^"]+)"\s*\(video\)') {
            $devices += $Matches[1]
        } elseif ($inVideoSection -and $line -match '^\s*\[dshow[^\]]*\]\s*"([^"]+)"' -and $line -notmatch 'Alternative name') {
            $devices += $Matches[1]
        }
    }

    return @($devices | Select-Object -Unique)
}

function Get-OrderedCameraList {
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory = $false)]
        [string[]]$AvailableDevices = @(),
        [Parameter(Mandatory = $false)]
        [string[]]$PreferredCameras = @(),
        [Parameter(Mandatory = $false)]
        [string[]]$IgnorePatterns = @('*IR*', '*Virtual*', '*OBS*')
    )

    if (-not $AvailableDevices -or $AvailableDevices.Count -eq 0) {
        return @()
    }

    $filtered = @()
    foreach ($dev in $AvailableDevices) {
        $ignored = $false
        foreach ($pattern in $IgnorePatterns) {
            if ($dev -like $pattern) {
                $ignored = $true
                break
            }
        }
        if (-not $ignored) {
            $filtered += $dev
        }
    }

    if ($filtered.Count -eq 0) {
        return @()
    }

    $ordered = @()
    foreach ($pref in $PreferredCameras) {
        if ([string]::IsNullOrWhiteSpace($pref)) { continue }
        foreach ($dev in $filtered) {
            if (($dev -eq $pref -or $dev -like "*$pref*") -and $ordered -notcontains $dev) {
                $ordered += $dev
            }
        }
    }
    foreach ($dev in $filtered) {
        if ($ordered -notcontains $dev) {
            $ordered += $dev
        }
    }

    return @($ordered)
}

function Select-PreferredCamera {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [string[]]$AvailableDevices = @(),
        [Parameter(Mandatory = $false)]
        [string[]]$PreferredCameras = @(),
        [Parameter(Mandatory = $false)]
        [string[]]$IgnorePatterns = @('*IR*', '*Virtual*', '*OBS*')
    )

    $ordered = @(Get-OrderedCameraList -AvailableDevices $AvailableDevices -PreferredCameras $PreferredCameras -IgnorePatterns $IgnorePatterns)
    if ($ordered.Count -eq 0) {
        return ''
    }
    return $ordered[0]
}

function Test-IsBlackFrame {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ImagePath,
        [double]$Threshold = 12.0
    )

    if (-not (Test-Path -LiteralPath $ImagePath)) {
        return $true
    }

    Add-Type -AssemblyName System.Drawing
    $bmp = $null
    try {
        $bmp = New-Object System.Drawing.Bitmap($ImagePath)
        $stepX = [Math]::Max(1, [int]($bmp.Width / 24))
        $stepY = [Math]::Max(1, [int]($bmp.Height / 24))
        $sum = 0.0
        $samples = 0

        for ($x = 0; $x -lt $bmp.Width; $x += $stepX) {
            for ($y = 0; $y -lt $bmp.Height; $y += $stepY) {
                $c = $bmp.GetPixel($x, $y)
                $luma = (0.299 * $c.R) + (0.587 * $c.G) + (0.114 * $c.B)
                $sum += $luma
                $samples++
            }
        }

        if ($samples -eq 0) { return $true }
        $meanLuma = $sum / $samples
        return ($meanLuma -lt $Threshold)
    } finally {
        if ($bmp) { $bmp.Dispose() }
    }
}

function Invoke-WebcamCapture {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$OutputPath,
        [Parameter(Mandatory = $false)]
        [string]$FfmpegPath = '',
        [Parameter(Mandatory = $false)]
        [string[]]$PreferredCameras = @(),
        [Parameter(Mandatory = $false)]
        [string[]]$IgnorePatterns = @('*IR*', '*Virtual*', '*OBS*'),
        [double]$BlackFrameThreshold = 12.0,
        [int]$TimeoutSeconds = 8
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if ([string]::IsNullOrWhiteSpace($FfmpegPath) -or -not (Test-Path -LiteralPath $FfmpegPath)) {
        $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
        if ($cmd) {
            $FfmpegPath = $cmd.Source
        } else {
            return [pscustomobject]@{
                status     = 'no_ffmpeg'
                photoPath  = ''
                cameraName = ''
                durationMs = $sw.ElapsedMilliseconds
                error      = 'ffmpeg not found (set camera.ffmpegPath in config.json or run Install.ps1 -InstallFfmpeg)'
            }
        }
    }

    $devices = @(Get-DirectShowVideoDevice -FfmpegPath $FfmpegPath)
    $cameras = @(Get-OrderedCameraList -AvailableDevices $devices -PreferredCameras $PreferredCameras -IgnorePatterns $IgnorePatterns)
    if ($cameras.Count -eq 0) {
        return [pscustomobject]@{
            status     = 'no_camera'
            photoPath  = ''
            cameraName = ''
            durationMs = $sw.ElapsedMilliseconds
            error      = 'No eligible DirectShow video camera found'
        }
    }

    $outDir = Split-Path -Parent $OutputPath
    if ($outDir -and -not (Test-Path -LiteralPath $outDir)) {
        New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    }

    $lastResult = $null
    foreach ($camera in $cameras) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FfmpegPath
        $psi.Arguments = "-hide_banner -loglevel error -f dshow -i video=`"$camera`" -vf `"select=gte(n\,5)`" -frames:v 1 -q:v 3 -y `"$OutputPath`""
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardOutput = $true
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true

        $proc = [System.Diagnostics.Process]::Start($psi)
        $stderr = $proc.StandardError.ReadToEnd()
        $exited = $proc.WaitForExit($TimeoutSeconds * 1000)
        if (-not $exited) {
            try { $proc.Kill() } catch { Write-Verbose $_.Exception.Message }
            $lastResult = [pscustomobject]@{
                status     = 'capture_timeout'
                photoPath  = ''
                cameraName = $camera
                durationMs = $sw.ElapsedMilliseconds
                error      = "ffmpeg timed out after ${TimeoutSeconds}s"
            }
            continue
        }

        if ($proc.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $OutputPath)) {
            $lastResult = [pscustomobject]@{
                status     = 'capture_failed'
                photoPath  = ''
                cameraName = $camera
                durationMs = $sw.ElapsedMilliseconds
                error      = $stderr.Trim()
            }
            continue
        }

        $isBlack = Test-IsBlackFrame -ImagePath $OutputPath -Threshold $BlackFrameThreshold
        $lastResult = [pscustomobject]@{
            status     = if ($isBlack) { 'black_frame' } else { 'captured' }
            photoPath  = $OutputPath
            cameraName = $camera
            durationMs = $sw.ElapsedMilliseconds
            error      = ''
        }

        # Stop as soon as we get a real non-black frame; otherwise fall through to the next camera (e.g. docked external webcam)
        if (-not $isBlack) {
            return $lastResult
        }
    }

    return $lastResult
}
