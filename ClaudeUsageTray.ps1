# ClaudeUsageTray - Windows tray indicator for Claude subscription usage.
# Port of the idea behind claudebar (Omarchy/Waybar): reads the Claude Code OAuth token
# from ~/.claude/.credentials.json and calls https://api.anthropic.com/api/oauth/usage.
# Read-only: it never refreshes or rewrites the token (Claude Code does that itself).

param([switch]$Once, [string]$Snapshot)

# ---------------- settings ----------------
$PollSeconds   = 60      # how often to query the API
$ShowRemaining = $false  # $true: icon shows % LEFT in session, $false: % USED (like claudebar)
$StaleMinutes  = 30      # keep showing the last numbers this long before the icon turns to "!"
# -------------------------------------------

$ErrorActionPreference = 'Stop'
$CredsPath = Join-Path $env:USERPROFILE '.claude\.credentials.json'
$ApiUrl    = 'https://api.anthropic.com/api/oauth/usage'
$LogPath   = Join-Path $env:LOCALAPPDATA 'ClaudeUsageTray\errors.log'

function Read-Creds {
    # Claude Code rewrites this file when it refreshes; a read mid-write can fail once.
    for ($i = 0; ; $i++) {
        try { return (Get-Content $CredsPath -Raw | ConvertFrom-Json).claudeAiOauth }
        catch { if ($i -ge 2) { throw }; Start-Sleep -Milliseconds 300 }
    }
}

function Get-Usage {
    if (-not (Test-Path $CredsPath)) { throw 'No login found. Log in to Claude Code first.' }
    $o = Read-Creds
    if (-not $o.accessToken) { throw 'No login found. Log in to Claude Code first.' }
    $expires = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$o.expiresAt)
    if ($expires -lt [DateTimeOffset]::UtcNow) { throw 'Login token expired. Open Claude Code to refresh it.' }
    $r = Invoke-RestMethod -Uri $ApiUrl -TimeoutSec 15 -Headers @{
        Authorization    = "Bearer $($o.accessToken)"
        'anthropic-beta' = 'oauth-2025-04-20'
    }
    [pscustomobject]@{ Data = $r; Plan = $o.subscriptionType }
}

function Format-Reset($iso) {
    if (-not $iso) { return '-' }
    $t = [DateTimeOffset]::Parse([string]$iso)
    $d = $t - [DateTimeOffset]::Now
    if ($d.TotalSeconds -le 0) { return 'now' }
    if ($d.TotalDays -ge 1) { return ('{0}d {1}h' -f [int][math]::Floor($d.TotalDays), $d.Hours) }
    if ($d.TotalHours -ge 1) { return ('{0}h {1:00}m' -f [int][math]::Floor($d.TotalHours), $d.Minutes) }
    return ('{0}m' -f [int][math]::Ceiling($d.TotalMinutes))
}

function Format-Bar([double]$pct) {
    $n = [int][math]::Round([math]::Min(100, [math]::Max(0, $pct)) / 10)
    ([string][char]0x2588 * $n) + ([string][char]0x2591 * (10 - $n))
}

if ($Once) {
    $u = Get-Usage; $d = $u.Data
    "Plan:    $($u.Plan)"
    if ($d.five_hour) { "Session: {0,3}% used  {1}  resets in {2}" -f [int]$d.five_hour.utilization, (Format-Bar $d.five_hour.utilization), (Format-Reset $d.five_hour.resets_at) }
    if ($d.seven_day) { "Weekly:  {0,3}% used  {1}  resets in {2}" -f [int]$d.seven_day.utilization, (Format-Bar $d.seven_day.utilization), (Format-Reset $d.seven_day.resets_at) }
    if ($d.seven_day_sonnet) { "Sonnet:  {0,3}% used" -f $d.seven_day_sonnet.utilization }
    if ($d.seven_day_opus)   { "Opus:    {0,3}% used" -f $d.seven_day_opus.utilization }
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Native {
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
}
'@
[Native]::SetProcessDPIAware() | Out-Null   # must run before any window exists, or everything is blurry
[System.Windows.Forms.Application]::EnableVisualStyles()

# single instance (a snapshot run may overlap the live tray)
if (-not $Snapshot) {
    $mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudeUsageTray')
    if (-not $mutex.WaitOne(0)) { exit }
}

$gx = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $script:DpiScale = $gx.DpiX / 96; $gx.Dispose()
function px([double]$v) { [int][math]::Round($v * $script:DpiScale) }

# ---------------- colours (always dark) ----------------
$C = @{
    Bg    = [System.Drawing.Color]::FromArgb(32, 32, 32)
    Track = [System.Drawing.Color]::FromArgb(58, 58, 58)
    Text  = [System.Drawing.Color]::FromArgb(242, 242, 242)
    Dim   = [System.Drawing.Color]::FromArgb(168, 168, 168)
    Warn  = [System.Drawing.Color]::FromArgb(240, 190, 90)
    Grey  = [System.Drawing.Color]::FromArgb(150, 150, 150)
}
function Get-LevelColor([double]$usedPct) {
    if ($usedPct -ge 90) { return [System.Drawing.Color]::FromArgb(255, 90, 90) }
    if ($usedPct -ge 75) { return [System.Drawing.Color]::FromArgb(255, 160, 60) }
    if ($usedPct -ge 50) { return [System.Drawing.Color]::FromArgb(240, 210, 80) }
    return [System.Drawing.Color]::FromArgb(110, 220, 130)
}

# ---------------- tray icon ----------------
$script:lastIcon = $null
function New-TextIcon([string]$text, [System.Drawing.Color]$fg, [switch]$Faded) {
    $size = [System.Windows.Forms.SystemInformation]::SmallIconSize.Width   # draw at the real tray size: sharp at any scaling
    $bmp = New-Object System.Drawing.Bitmap $size, $size
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.Clear([System.Drawing.Color]::Transparent)
    $g.ScaleTransform($size / 32, $size / 32)   # artwork below is laid out on a 32x32 grid
    if ($Faded) { $fg = [System.Drawing.Color]::FromArgb(120, $fg) }
    # rabbit silhouette: two long ears + round head, outlined in the level colour
    $bg = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(240, 30, 30, 30))
    $pen = New-Object System.Drawing.Pen $fg, 2
    $inner = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb([int]($fg.A * 0.6), $fg))
    foreach ($x in 5, 18) {                 # ears
        $g.FillEllipse($bg, $x, 1, 9, 17)
        $g.DrawEllipse($pen, $x, 1, 9, 17)
        $g.FillEllipse($inner, $x + 3, 4, 3, 11)
    }
    $inner.Dispose()
    $g.FillEllipse($bg, 2, 10, 28, 21)      # head (covers ear bases)
    $g.DrawEllipse($pen, 3, 11, 26, 19)
    $fontSize = if ($text.Length -ge 3) { 10 } else { 13 }
    $font = New-Object System.Drawing.Font 'Segoe UI', $fontSize, ([System.Drawing.FontStyle]::Bold), ([System.Drawing.GraphicsUnit]::Pixel)
    $sf = New-Object System.Drawing.StringFormat
    $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
    $brush = New-Object System.Drawing.SolidBrush $fg
    $g.DrawString($text, $font, $brush, (New-Object System.Drawing.RectangleF 3, 12, 26, 19), $sf)
    $g.Dispose(); $font.Dispose(); $brush.Dispose(); $bg.Dispose(); $pen.Dispose()
    $h = $bmp.GetHicon(); $bmp.Dispose()
    $icon = [System.Drawing.Icon]::FromHandle($h)
    if ($script:lastIcon) { [Native]::DestroyIcon($script:lastIcon.Handle) | Out-Null; $script:lastIcon.Dispose() }
    $script:lastIcon = $icon
    $icon
}

# ---------------- state ----------------
$script:last    = $null                # last good result: @{ Data; Plan }
$script:lastOk  = [DateTime]::MinValue
$script:status  = 'Loading...'
$script:stale   = $false
$script:fails   = 0
$script:retryAt = [DateTime]::MinValue
$script:backoff = 0

# ---------------- card ----------------
$FontTitle = New-Object System.Drawing.Font 'Segoe UI Semibold', 11
$FontPct   = New-Object System.Drawing.Font 'Segoe UI Semibold', 13
$FontBody  = New-Object System.Drawing.Font 'Segoe UI', 9.5
$FontSmall = New-Object System.Drawing.Font 'Segoe UI', 8.5
$CardW = px 300

function Get-Extra {
    $d = $script:last.Data; $x = @()
    if ($d.seven_day_sonnet) { $x += 'Sonnet {0}%' -f [int]$d.seven_day_sonnet.utilization }
    if ($d.seven_day_opus)   { $x += 'Opus {0}%'   -f [int]$d.seven_day_opus.utilization }
    if ($x) { 'Weekly by model: ' + ($x -join ', ') }
}

function Get-CardHeight {
    if (-not $script:last) { return px 96 }
    $h = 234; if (Get-Extra) { $h += 22 }   # matches the layout in Draw-Card: 52 + 2 rows of 72 + status
    px $h
}

function New-RoundRect([float]$x, [float]$y, [float]$w, [float]$h) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $r = [math]::Min($h, $w)
    $p.AddArc($x, $y, $r, $h, 90, 180); $p.AddArc($x + $w - $r, $y, $r, $h, 270, 180); $p.CloseFigure()
    $p
}

function Draw-Text($g, $text, $font, $color, $x, $y, $w, $h, [switch]$Right) {
    $f = [System.Windows.Forms.TextFormatFlags]'NoPadding, SingleLine, VerticalCenter, EndEllipsis'
    if ($Right) { $f = $f -bor [System.Windows.Forms.TextFormatFlags]::Right }
    [System.Windows.Forms.TextRenderer]::DrawText($g, $text, $font, (New-Object System.Drawing.Rectangle $x, $y, $w, $h), $color, $f)
}

function Draw-Row($g, [int]$y, [string]$label, $win) {
    $pad = px 18; $w = $CardW - 2 * $pad
    $used = [double]$win.utilization
    $col = if ($script:stale) { $C.Grey } else { Get-LevelColor $used }
    Draw-Text $g $label $FontBody $C.Dim $pad $y $w (px 22)
    Draw-Text $g ('{0}%' -f [int][math]::Round($used)) $FontPct $C.Text $pad ($y - (px 2)) $w (px 24) -Right
    $by = $y + (px 28); $bh = px 8
    $track = New-Object System.Drawing.SolidBrush $C.Track
    $p = New-RoundRect $pad $by $w $bh; $g.FillPath($track, $p); $p.Dispose(); $track.Dispose()
    if ($used -gt 0) {
        $fill = New-Object System.Drawing.SolidBrush $col
        $p = New-RoundRect $pad $by ([math]::Max($bh, $w * [math]::Min(100, $used) / 100)) $bh
        $g.FillPath($fill, $p); $p.Dispose(); $fill.Dispose()
    }
    Draw-Text $g ('Resets in ' + (Format-Reset $win.resets_at)) $FontSmall $C.Dim $pad ($by + (px 14)) $w (px 18)
}

function Draw-Card($g) {
    $g.Clear($C.Bg); $g.SmoothingMode = 'AntiAlias'
    $pad = px 18; $w = $CardW - 2 * $pad
    Draw-Text $g 'Claude usage' $FontTitle $C.Text $pad (px 14) $w (px 24)
    if ($script:last) {
        $d = $script:last.Data
        $plan = [string]$script:last.Plan
        if ($plan) { Draw-Text $g ($plan.Substring(0, 1).ToUpper() + $plan.Substring(1)) $FontBody $C.Dim $pad (px 14) $w (px 24) -Right }
        $y = 52
        if ($d.five_hour) { Draw-Row $g (px $y) 'Session' $d.five_hour; $y += 72 }
        if ($d.seven_day) { Draw-Row $g (px $y) 'Weekly'  $d.seven_day; $y += 72 }
        $extra = Get-Extra
        if ($extra) { Draw-Text $g $extra $FontSmall $C.Dim $pad (px ($y + 4)) $w (px 18); $y += 22 }
        $sy = px ($y + 10)
    } else { $sy = px 50 }
    $sc = if ($script:stale -or -not $script:last) { $C.Warn } else { $C.Dim }
    $r = New-Object System.Drawing.Rectangle $pad, $sy, $w, (px 34)
    [System.Windows.Forms.TextRenderer]::DrawText($g, $script:status, $FontSmall, $r, $sc, [System.Windows.Forms.TextFormatFlags]'NoPadding, WordBreak')
}

if ($Snapshot) {
    # debug aid: render the card with live data to a PNG and exit
    try { $script:last = Get-Usage; $script:status = 'Updated {0:HH:mm}' -f (Get-Date) } catch { $script:status = $_.Exception.Message }
    $bmp = New-Object System.Drawing.Bitmap $CardW, (Get-CardHeight)
    $g = [System.Drawing.Graphics]::FromImage($bmp); Draw-Card $g; $g.Dispose()
    $bmp.Save($Snapshot); $bmp.Dispose()
    return
}

$card = New-Object System.Windows.Forms.Form
$card.FormBorderStyle = 'None'; $card.ShowInTaskbar = $false; $card.TopMost = $true
$card.StartPosition = 'Manual'; $card.BackColor = $C.Bg; $card.KeyPreview = $true
$card.Text = 'Claude usage'
[System.Windows.Forms.Control].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'Instance,NonPublic').SetValue($card, $true)
$card.add_Paint({ param($s, $e) Draw-Card $e.Graphics })
$script:hiddenAt = [DateTime]::MinValue
$card.add_Deactivate({ $card.Hide(); $script:hiddenAt = [DateTime]::Now })
$card.add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Escape') { $card.Hide() } })
$card.add_HandleCreated({
    $v = 2;        [Native]::DwmSetWindowAttribute($card.Handle, 33, [ref]$v, 4) | Out-Null   # Win11 rounded corners
    $v = 0x3A3A3A; [Native]::DwmSetWindowAttribute($card.Handle, 34, [ref]$v, 4) | Out-Null   # subtle border colour
})

function Show-Card {
    # clicking the icon while the card is open fires Deactivate first; don't reopen it straight away
    if (([DateTime]::Now - $script:hiddenAt).TotalMilliseconds -lt 250) { return }
    $wa = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position).WorkingArea
    $card.Size = New-Object System.Drawing.Size $CardW, (Get-CardHeight)
    # shortcut: always anchors bottom-right of the work area, fine unless the taskbar is on the top or left
    $card.Location = New-Object System.Drawing.Point ($wa.Right - $CardW - (px 12)), ($wa.Bottom - $card.Height - (px 12))
    $card.Show(); $card.Activate(); $card.Invalidate()
}

# ---------------- tray + menu ----------------
$tray = New-Object System.Windows.Forms.NotifyIcon
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$tray.ContextMenuStrip = $menu
$tray.Visible = $true

$miRefresh = $menu.Items.Add('Refresh now')
$miWeb     = $menu.Items.Add('Open claude.ai usage page')
$miAuto    = $menu.Items.Add('Start with Windows')
$menu.Items.Add('-') | Out-Null
$miExit    = $menu.Items.Add('Exit')

$StartupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'ClaudeUsageTray.lnk'
$miAuto.Checked = Test-Path $StartupLnk

function Write-Log([string]$msg) {
    try {
        $dir = Split-Path $LogPath
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir | Out-Null }
        if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt 200KB) { Remove-Item $LogPath }
        Add-Content -Path $LogPath -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg) -Encoding utf8
    } catch {}
}

function Set-Tip([string]$t) { if ($t.Length -gt 63) { $t = $t.Substring(0, 63) }; $tray.Text = $t }

function Update-Usage {
    if ([DateTime]::Now -lt $script:retryAt) { return }
    try {
        $u = Get-Usage
        $script:last = $u; $script:lastOk = [DateTime]::Now; $script:fails = 0; $script:backoff = 0
        $script:status = 'Updated {0:HH:mm}' -f $script:lastOk
        $timer.Interval = $PollSeconds * 1000
    } catch {
        $raw = $_.Exception.Message; $msg = $raw
        $resp = $_.Exception.Response
        $code = if ($resp) { [int]$resp.StatusCode } else { 0 }
        if ($code -eq 429) {
            # the server often sends Retry-After: 0 here, so back off on our own: 2, 4, 8, 15 min
            $script:backoff = [math]::Min([math]::Max($script:backoff * 2, 120), 900)
            $ra = 0; try { $ra = [int]$resp.Headers['Retry-After'] } catch {}
            $script:retryAt = [DateTime]::Now.AddSeconds([math]::Min([math]::Max($ra, $script:backoff), 3600))
            $msg = 'Claude is limiting requests. Next try at {0:HH:mm}.' -f $script:retryAt
        } elseif ($code -eq 401 -or $code -eq 403) {
            $msg = 'Claude rejected the login token. Open Claude Code to refresh it.'
        } elseif ($_.Exception -is [System.Net.WebException] -and -not $resp) {
            $msg = "Can't reach Claude. Check your connection."
        }
        Write-Log ('{0}  {1}' -f $(if ($code) { "HTTP $code" } else { $_.Exception.GetType().Name }), $raw)
        # retry soon after a blip (Wi-Fi drop, wake from sleep), then fall back to the normal pace
        $script:fails++
        $timer.Interval = 1000 * $(if ($code -eq 429) { $PollSeconds } else { switch ($script:fails) { 1 { 10 } 2 { 30 } default { $PollSeconds } } })
        $script:status = if ($script:last) { 'Not updated since {0:HH:mm}. {1}' -f $script:lastOk, $msg } else { $msg }
    }

    # one missed poll is normal (rate limits); only fade once the numbers are 5+ minutes old
    $age = ([DateTime]::Now - $script:lastOk).TotalMinutes
    $script:stale = $age -ge 5
    $fresh = $script:last -and ([DateTime]::Now - $script:lastOk).TotalMinutes -lt $StaleMinutes
    if ($fresh) {
        $d = $script:last.Data
        $s = $d.five_hour; if (-not $s) { $s = $d.seven_day }   # some plans have no 5h window
        $used = [double]$s.utilization
        $shown = if ($ShowRemaining) { [math]::Max(0, 100 - $used) } else { $used }
        $tray.Icon = New-TextIcon ([string][int][math]::Round($shown)) (Get-LevelColor $used) -Faded:$script:stale
        $tip = 'Claude session {0}% used, resets in {1}' -f [int]$used, (Format-Reset $s.resets_at)
        if ($script:stale) { $tip = ('(not updated since {0:HH:mm}) ' -f $script:lastOk) + $tip }
        Set-Tip $tip
    } else {
        $tray.Icon = New-TextIcon '!' $C.Grey
        Set-Tip ('Claude usage: ' + $script:status)
    }
    if ($card.Visible) { $card.Size = New-Object System.Drawing.Size $CardW, (Get-CardHeight); $card.Invalidate() }
}

$tray.add_MouseUp({ param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Card }
})
$miRefresh.add_Click({ $script:retryAt = [DateTime]::MinValue; Update-Usage })
$miWeb.add_Click({ Start-Process 'https://claude.ai/settings/usage' })
$miAuto.add_Click({
    if (Test-Path $StartupLnk) { Remove-Item $StartupLnk -Force; $miAuto.Checked = $false }
    else {
        $ws = New-Object -ComObject WScript.Shell
        $lnk = $ws.CreateShortcut($StartupLnk)
        $lnk.TargetPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $lnk.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "{0}"' -f $PSCommandPath
        $lnk.WorkingDirectory = $PSScriptRoot
        $lnk.Save(); $miAuto.Checked = $true
    }
})
$miExit.add_Click({ $timer.Stop(); $card.Close(); $tray.Visible = $false; $tray.Dispose(); [System.Windows.Forms.Application]::Exit() })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $PollSeconds * 1000
$timer.add_Tick({ Update-Usage })
$timer.Start()

$tray.Icon = New-TextIcon '..' $C.Grey
Update-Usage
[System.Windows.Forms.Application]::Run()
$mutex.ReleaseMutex()
