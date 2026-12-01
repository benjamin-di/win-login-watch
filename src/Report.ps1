#Requires -Version 5.1
Set-StrictMode -Version Latest

function ConvertTo-ThumbnailBase64 {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ImagePath,
        [int]$MaxWidth = 480
    )

    if (-not (Test-Path -LiteralPath $ImagePath)) {
        return ''
    }

    Add-Type -AssemblyName System.Drawing
    $src = $null
    $dst = $null
    $gfx = $null
    $ms = $null
    try {
        $src = New-Object System.Drawing.Bitmap($ImagePath)
        $targetW = [Math]::Min($src.Width, $MaxWidth)
        $targetH = [Math]::Max(1, [int]([Math]::Round($src.Height * ($targetW / [double]$src.Width))))

        $dst = New-Object System.Drawing.Bitmap($targetW, $targetH)
        $gfx = [System.Drawing.Graphics]::FromImage($dst)
        $gfx.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $gfx.DrawImage($src, 0, 0, $targetW, $targetH)

        $ms = New-Object System.IO.MemoryStream
        $dst.Save($ms, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        return [Convert]::ToBase64String($ms.ToArray())
    } catch {
        Write-Verbose "Thumbnail generation failed for ${ImagePath}: $($_.Exception.Message)"
        return ''
    } finally {
        if ($gfx) { $gfx.Dispose() }
        if ($dst) { $dst.Dispose() }
        if ($src) { $src.Dispose() }
        if ($ms) { $ms.Dispose() }
    }
}

function Format-LoginWatchHtmlReport {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $false)]
        [object[]]$Entries = @(),
        [int]$MaxWidth = 480
    )

    $enc = {
        param([string]$s)
        if ([string]::IsNullOrEmpty($s)) { return '' }
        return [System.Net.WebUtility]::HtmlEncode($s)
    }

    $ordered = @($Entries | Sort-Object timestamp -Descending)
    $totalCount = $ordered.Count
    $failedCount = @($ordered | Where-Object { $_.category -eq 'failed_login' }).Count
    $successCount = @($ordered | Where-Object { $_.category -eq 'login_success' }).Count
    $photoCount = @($ordered | Where-Object { $_.cameraStatus -eq 'captured' -and $_.photoPath }).Count

    $cards = @()
    foreach ($e in $ordered) {
        $isFail = ($e.category -eq 'failed_login')
        $catClass = if ($isFail) { 'fail' } else { 'ok' }
        $catLabel = if ($isFail) { 'FAILED LOGIN' } elseif ($e.category -eq 'login_success') { 'LOGIN / UNLOCK' } else { ([string]$e.category).ToUpperInvariant() }

        $ts = & $enc ([string]$e.timestamp)
        $user = & $enc ([string]$e.username)
        $method = & $enc "$($e.authMethod) (Event $($e.eventId))"
        $reason = & $enc ([string]$e.reason)
        $wifi = & $enc ([string]$e.wifiSsid)
        $cam = & $enc ([string]$e.cameraName)
        $camStatus = & $enc ([string]$e.cameraStatus)

        $imgHtml = ''
        if ($e.photoPath -and (Test-Path -LiteralPath $e.photoPath)) {
            $b64 = ConvertTo-ThumbnailBase64 -ImagePath $e.photoPath -MaxWidth $MaxWidth
            if ($b64) {
                $imgHtml = "<div class='photo'><img src='data:image/jpeg;base64,$b64' alt='Webcam capture' onclick='openModal(this.src)' /></div>"
            }
        }

        $metaParts = @("<span><strong>User:</strong> $user</span>", "<span><strong>Method:</strong> $method</span>")
        if ($wifi) { $metaParts += "<span><strong>Wi-Fi:</strong> $wifi</span>" }
        if ($camStatus) {
            $camLabel = if ($cam) { "$camStatus ($cam)" } else { $camStatus }
            $metaParts += "<span><strong>Camera:</strong> $camLabel</span>"
        }
        $metaHtml = $metaParts -join ' &middot; '

        $cards += @"
<article class="card $catClass" data-cat="$catClass">
  <div class="card-head">
    <span class="badge $catClass">$catLabel</span>
    <span class="ts">$ts</span>
  </div>
  <div class="reason">$reason</div>
  <div class="meta">$metaHtml</div>
  $imgHtml
</article>
"@
    }

    $cardsHtml = if ($cards.Count -gt 0) {
        $cards -join "`n"
    } else {
        '<p class="empty">No recorded login events found.</p>'
    }

    $generatedAt = & $enc ([DateTimeOffset]::Now.ToString('yyyy-MM-dd HH:mm:ss zzz'))
    $hostName = & $enc $env:COMPUTERNAME

    return @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>win-login-watch Report — $hostName</title>
<style>
  :root { --bg:#f3f4f6; --surface:#ffffff; --text:#111827; --muted:#6b7280; --border:#e5e7eb; --fail:#b91c1c; --fail-bg:#fef2f2; --ok:#047857; --ok-bg:#ecfdf5; }
  @media (prefers-color-scheme: dark) {
    :root { --bg:#0f172a; --surface:#1e293b; --text:#f1f5f9; --muted:#94a3b8; --border:#334155; --fail:#f87171; --fail-bg:#450a0a; --ok:#34d399; --ok-bg:#064e3b; }
  }
  * { box-sizing:border-box; }
  body { margin:0; padding:24px 16px; background:var(--bg); color:var(--text); font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif; }
  .wrap { max-width:860px; margin:0 auto; }
  header { display:flex; justify-content:space-between; align-items:flex-end; flex-wrap:wrap; gap:12px; margin-bottom:18px; }
  h1 { margin:0; font-size:22px; }
  .sub { color:var(--muted); font-size:13px; margin-top:4px; }
  .stats { display:grid; grid-template-columns:repeat(auto-fit,minmax(150px,1fr)); gap:10px; margin-bottom:16px; }
  .stat { background:var(--surface); border:1px solid var(--border); border-radius:8px; padding:12px 14px; }
  .stat .num { font-size:24px; font-weight:700; }
  .stat .lbl { font-size:12px; color:var(--muted); text-transform:uppercase; letter-spacing:0.05em; }
  .filters { display:flex; gap:8px; margin-bottom:16px; }
  button { background:var(--surface); color:var(--text); border:1px solid var(--border); border-radius:6px; padding:6px 12px; cursor:pointer; font-size:13px; font-weight:600; }
  button.active { background:#2563eb; color:#fff; border-color:#2563eb; }
  .card { background:var(--surface); border:1px solid var(--border); border-left:4px solid var(--border); border-radius:8px; padding:14px 16px; margin-bottom:12px; }
  .card.fail { border-left-color:var(--fail); }
  .card.ok { border-left-color:var(--ok); }
  .card-head { display:flex; justify-content:space-between; align-items:center; gap:8px; flex-wrap:wrap; }
  .badge { font-size:11px; font-weight:700; padding:3px 8px; border-radius:999px; }
  .badge.fail { background:var(--fail-bg); color:var(--fail); }
  .badge.ok { background:var(--ok-bg); color:var(--ok); }
  .ts { color:var(--muted); font-size:12px; font-family:ui-monospace,Consolas,monospace; }
  .reason { font-size:15px; font-weight:600; margin:8px 0 4px; }
  .meta { font-size:13px; color:var(--muted); line-height:1.5; }
  .photo { margin-top:10px; }
  .photo img { max-width:320px; width:100%; border-radius:6px; border:1px solid var(--border); cursor:zoom-in; display:block; }
  .empty { color:var(--muted); text-align:center; padding:32px; }
  #modal { display:none; position:fixed; inset:0; background:rgba(0,0,0,0.85); align-items:center; justify-content:center; padding:20px; z-index:99; cursor:zoom-out; }
  #modal img { max-width:95vw; max-height:92vh; border-radius:8px; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div>
      <h1>win-login-watch — $hostName</h1>
      <div class="sub">Generated $generatedAt &middot; Local static report (delete after viewing if stored in Temp)</div>
    </div>
  </header>
  <section class="stats">
    <div class="stat"><div class="num">$totalCount</div><div class="lbl">Shown Events</div></div>
    <div class="stat"><div class="num" style="color:var(--fail)">$failedCount</div><div class="lbl">Failed Attempts</div></div>
    <div class="stat"><div class="num" style="color:var(--ok)">$successCount</div><div class="lbl">Logins / Unlocks</div></div>
    <div class="stat"><div class="num">$photoCount</div><div class="lbl">Photos Captured</div></div>
  </section>
  <div class="filters">
    <button id="btn-all" class="active" onclick="filterEvents('all')">All ($totalCount)</button>
    <button id="btn-fail" onclick="filterEvents('fail')">Failed Only ($failedCount)</button>
  </div>
  <main id="timeline">
$cardsHtml
  </main>
</div>
<div id="modal" onclick="this.style.display='none'"><img id="modal-img" src="" alt="Full photo" /></div>
<script>
function filterEvents(mode) {
  document.getElementById('btn-all').classList.toggle('active', mode === 'all');
  document.getElementById('btn-fail').classList.toggle('active', mode === 'fail');
  document.querySelectorAll('.card').forEach(function(el) {
    el.style.display = (mode === 'all' || el.dataset.cat === 'fail') ? 'block' : 'none';
  });
}
function openModal(src) {
  document.getElementById('modal-img').src = src;
  document.getElementById('modal').style.display = 'flex';
}
</script>
</body>
</html>
"@
}
