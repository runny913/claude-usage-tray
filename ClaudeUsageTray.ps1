# ClaudeUsageTray - Windows tray indicator for Claude subscription usage.
# Port of the idea behind claudebar (Omarchy/Waybar): reads the Claude Code OAuth token
# from ~/.claude/.credentials.json and calls https://api.anthropic.com/api/oauth/usage.
# Read-only: it never refreshes or rewrites the token (Claude Code does that itself).

param([switch]$Once)

# ---------------- settings ----------------
$PollSeconds   = 60      # how often to query the API
$ShowRemaining = $false  # $true: icon shows % LEFT in session, $false: % USED (like claudebar)
# -------------------------------------------

$ErrorActionPreference = 'Stop'
$CredsPath = Join-Path $env:USERPROFILE '.claude\.credentials.json'
$ApiUrl    = 'https://api.anthropic.com/api/oauth/usage'

function Get-Usage {
    if (-not (Test-Path $CredsPath)) { throw 'No ~/.claude/.credentials.json - log in to Claude Code first.' }
    $o = (Get-Content $CredsPath -Raw | ConvertFrom-Json).claudeAiOauth
    if (-not $o.accessToken) { throw 'No OAuth token in credentials file.' }
    $expires = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$o.expiresAt)
    if ($expires -lt [DateTimeOffset]::UtcNow) { throw 'Token expired - run Claude Code once to refresh it.' }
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
public static class IconUtil { [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h); }
'@

# single instance
$mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudeUsageTray')
if (-not $mutex.WaitOne(0)) { exit }

$script:lastIcon = $null
function New-TextIcon([string]$text, [System.Drawing.Color]$fg) {
    $size = 32
    $bmp = New-Object System.Drawing.Bitmap $size, $size
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $g.Clear([System.Drawing.Color]::Transparent)
    # rabbit silhouette: two long ears + round head, outlined in the level colour
    $bg = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(240, 30, 30, 30))
    $pen = New-Object System.Drawing.Pen $fg, 2
    $inner = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(150, $fg))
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
    if ($script:lastIcon) { [IconUtil]::DestroyIcon($script:lastIcon.Handle) | Out-Null; $script:lastIcon.Dispose() }
    $script:lastIcon = $icon
    $icon
}

function Get-LevelColor([double]$usedPct) {
    if ($usedPct -ge 90) { return [System.Drawing.Color]::FromArgb(255, 90, 90) }
    if ($usedPct -ge 75) { return [System.Drawing.Color]::FromArgb(255, 160, 60) }
    if ($usedPct -ge 50) { return [System.Drawing.Color]::FromArgb(240, 210, 80) }
    return [System.Drawing.Color]::FromArgb(110, 220, 130)
}

$tray = New-Object System.Windows.Forms.NotifyIcon
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$tray.ContextMenuStrip = $menu
$tray.Visible = $true

$miSession = $menu.Items.Add('Session: ...');  $miSession.Enabled = $false
$miWeekly  = $menu.Items.Add('Weekly: ...');   $miWeekly.Enabled  = $false
$miExtra   = $menu.Items.Add('');              $miExtra.Enabled   = $false; $miExtra.Visible = $false
$miStatus  = $menu.Items.Add('');              $miStatus.Enabled  = $false
$menu.Items.Add('-') | Out-Null
$miRefresh = $menu.Items.Add('Refresh now')
$miWeb     = $menu.Items.Add('Open claude.ai usage page')
$miAuto    = $menu.Items.Add('Start with Windows')
$menu.Items.Add('-') | Out-Null
$miExit    = $menu.Items.Add('Exit')

$StartupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'ClaudeUsageTray.lnk'
$miAuto.Checked = Test-Path $StartupLnk

$script:retryAt = [DateTime]::MinValue
function Update-Usage {
    if ([DateTime]::Now -lt $script:retryAt) { return }
    try {
        $u = Get-Usage; $d = $u.Data
        $s = $d.five_hour
        if (-not $s) { $s = $d.seven_day }   # some plans have no 5h window
        $used = [double]$s.utilization
        $shown = if ($ShowRemaining) { [math]::Max(0, 100 - $used) } else { $used }
        $tray.Icon = New-TextIcon ([string][int][math]::Round($shown)) (Get-LevelColor $used)

        $sReset = Format-Reset $s.resets_at
        $miSession.Text = 'Session: {0}% used, {1}% left  {2}  reset in {3}' -f [int]$used, [int](100 - $used), (Format-Bar $used), $sReset
        if ($d.seven_day) {
            $w = [double]$d.seven_day.utilization
            $miWeekly.Text = 'Weekly:  {0}% used, {1}% left  {2}  reset in {3}' -f [int]$w, [int](100 - $w), (Format-Bar $w), (Format-Reset $d.seven_day.resets_at)
        } else { $miWeekly.Text = 'Weekly: -' }
        $extra = @()
        if ($d.seven_day_sonnet) { $extra += 'Sonnet {0}%' -f [int]$d.seven_day_sonnet.utilization }
        if ($d.seven_day_opus)   { $extra += 'Opus {0}%'   -f [int]$d.seven_day_opus.utilization }
        $miExtra.Visible = $extra.Count -gt 0; $miExtra.Text = 'Weekly by model: ' + ($extra -join ', ')
        $miStatus.Text = 'Plan: {0}  |  updated {1:HH:mm:ss}' -f $u.Plan, (Get-Date)

        $tip = 'Claude session {0}% used ({1}% left), reset {2}' -f [int]$used, [int](100 - $used), $sReset
        if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
        $tray.Text = $tip
    } catch {
        $msg = $_.Exception.Message
        $resp = $_.Exception.Response
        if ($resp -and [int]$resp.StatusCode -eq 429) {
            $ra = 300; try { $ra = [int]$resp.Headers['Retry-After'] } catch {}
            $script:retryAt = [DateTime]::Now.AddSeconds([math]::Min([math]::Max($ra, 60), 3600))
            $msg = 'Rate limited, retry at {0:HH:mm}' -f $script:retryAt
        }
        $tray.Icon = New-TextIcon '!' ([System.Drawing.Color]::FromArgb(180, 180, 180))
        $miStatus.Text = 'Error: ' + $msg
        $t = 'Claude usage: ' + $msg; if ($t.Length -gt 63) { $t = $t.Substring(0, 63) }
        $tray.Text = $t
    }
}

$tray.add_MouseUp({ param($s, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $m = [System.Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu', [System.Reflection.BindingFlags]'Instance,NonPublic')
        $m.Invoke($tray, $null)
    }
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
$miExit.add_Click({ $timer.Stop(); $tray.Visible = $false; $tray.Dispose(); [System.Windows.Forms.Application]::Exit() })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = $PollSeconds * 1000
$timer.add_Tick({ Update-Usage })
$timer.Start()

$tray.Icon = New-TextIcon '..' ([System.Drawing.Color]::Gray)
Update-Usage
[System.Windows.Forms.Application]::Run()
$mutex.ReleaseMutex()
