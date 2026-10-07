<# : NowPlaying.bat - just double-click this file
@echo off
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "iex (Get-Content -LiteralPath '%~f0' -Raw)"
exit /b
#>

# ---------------------------------------------------------------------------
# Now Playing - desktop widget for YouTube Music (Windows 10/11)
# Shows the current song + album art in the corner of your desktop with
# prev / play-pause / next. Uses Windows' built-in media controls, so it works
# with YT Music in Chrome/Edge, the YT Music app, or anything else playing.
#   left-drag  = move it
#   right-click = keep on top / close
# ---------------------------------------------------------------------------

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$ErrorActionPreference = 'Stop'

try {
Add-Type -AssemblyName System.Runtime.WindowsRuntime
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class NPWin {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool ReleaseCapture();
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
}
"@
[void][NPWin]::SetProcessDPIAware()

# load the Windows media APIs
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType = WindowsRuntime]

$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

function Await($op, [Type]$type, [int]$timeout = 3000) {
    $task = $asTask.MakeGenericMethod($type).Invoke($null, @($op))
    if (-not $task.Wait($timeout)) { return $null }
    return $task.Result
}

# ---------- look ----------
$gTmp = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $Scale = $gTmp.DpiX / 96; $gTmp.Dispose()
function Px([double]$v) { [int][math]::Round($v * $Scale) }

$Col = @{
    Card   = [Drawing.Color]::FromArgb(20, 20, 24)
    Edge   = [Drawing.Color]::FromArgb(43, 43, 51)
    Fg     = [Drawing.Color]::FromArgb(244, 244, 245)
    Dim    = [Drawing.Color]::FromArgb(154, 154, 163)
    Accent = [Drawing.Color]::FromArgb(255, 78, 69)
    Track  = [Drawing.Color]::FromArgb(46, 46, 54)
    ArtBg  = [Drawing.Color]::FromArgb(38, 38, 45)
}
$fTitle  = [Drawing.Font]::new('Segoe UI Semibold', 11)
$fArtist = [Drawing.Font]::new('Segoe UI', 9)
$fTime   = [Drawing.Font]::new('Segoe UI', 8)
$fIcon   = [Drawing.Font]::new('Segoe MDL2 Assets', 12)
$fNote   = [Drawing.Font]::new('Segoe MDL2 Assets', 22)
$Glyph = @{ Prev = [string][char]0xE892; Next = [string][char]0xE893; Play = [string][char]0xE768; Pause = [string][char]0xE769; Note = [string][char]0xE8D6 }

$TF = [Windows.Forms.TextFormatFlags]
$fLeft   = $TF::Left -bor $TF::VerticalCenter -bor $TF::SingleLine -bor $TF::EndEllipsis -bor $TF::NoPrefix -bor $TF::NoPadding
$fRight  = $TF::Right -bor $TF::VerticalCenter -bor $TF::SingleLine -bor $TF::NoPrefix -bor $TF::NoPadding
$fCenter = $TF::HorizontalCenter -bor $TF::VerticalCenter -bor $TF::SingleLine -bor $TF::NoPrefix -bor $TF::NoPadding

function RoundPath([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = [Drawing.Drawing2D.GraphicsPath]::new()
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return ,$p
}

# ---------- state ----------
$st = @{
    Session = $null; Key = $null; Title = 'Nothing playing'; Artist = 'Play something in YouTube Music'
    Playing = $false; Pos = 0.0; End = 0.0; Stamp = [DateTime]::Now
    Art = $null; ArtOk = $false; ArtTries = 0; Hover = -1; Tick = 0; PollSoon = $false
}

function CurPos {
    $p = $st.Pos
    if ($st.Playing) { $p += ([DateTime]::Now - $st.Stamp).TotalSeconds }
    if ($st.End -gt 0) { $p = [math]::Min($p, $st.End) }
    return [math]::Max(0, $p)
}
function Fmt($sec) { $t = [int][math]::Floor($sec); return ('{0}:{1:00}' -f [int][math]::Floor($t / 60), ($t % 60)) }

function IsPlaying($sess) {
    try { return ("$($sess.GetPlaybackInfo().PlaybackStatus)" -eq 'Playing') } catch { return $false }
}

function SetArt($img) {
    if ($st.Art) { $st.Art.Dispose() }
    $st.Art = $img
}

function GetArt($ref) {
    if (-not $ref) { return $null }
    try {
        $ras = Await ($ref.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
        if (-not $ras) { return $null }
        $net = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($ras)
        $mem = [IO.MemoryStream]::new()
        $net.CopyTo($mem); $net.Dispose()
        if ($mem.Length -eq 0) { return $null }
        $mem.Position = 0
        $src = [Drawing.Image]::FromStream($mem)
        # center-crop to a square (YouTube thumbnails are often 16:9)
        $m = [math]::Min($src.Width, $src.Height)
        $bmp = [Drawing.Bitmap]::new($m, $m)
        $gb = [Drawing.Graphics]::FromImage($bmp)
        $gb.DrawImage($src, [Drawing.Rectangle]::new(0, 0, $m, $m),
            [Drawing.Rectangle]::new([int](($src.Width - $m) / 2), [int](($src.Height - $m) / 2), $m, $m),
            [Drawing.GraphicsUnit]::Pixel)
        $gb.Dispose(); $src.Dispose()
        return ,$bmp
    } catch { return $null }
}

function Poll {
    $sess = $null
    try {
        $sessions = @($mgr.GetSessions())
        $cur = $mgr.GetCurrentSession()
        if ($cur -and (IsPlaying $cur)) { $sess = $cur }
        else {
            foreach ($x in $sessions) { if (IsPlaying $x) { $sess = $x; break } }
            if (-not $sess) { if ($cur) { $sess = $cur } elseif ($sessions.Count) { $sess = $sessions[0] } }
        }
    } catch { }
    $st.Session = $sess

    if (-not $sess) {
        if ($st.Key -ne 'none') {
            $st.Key = 'none'; $st.Title = 'Nothing playing'; $st.Artist = 'Play something in YouTube Music'
            $st.Playing = $false; $st.End = 0.0; SetArt $null
        }
        return
    }

    try {
        $props = Await ($sess.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
        if (-not $props) { return }
        $tl = $sess.GetTimelineProperties()
        $playing = IsPlaying $sess
        $pos = $tl.Position.TotalSeconds
        $end = $tl.EndTime.TotalSeconds
        # browsers only report position every so often - estimate where we are now
        if ($playing) {
            $d = ([DateTimeOffset]::Now - $tl.LastUpdatedTime).TotalSeconds
            if ($d -ge 0 -and $d -lt 3600) { $pos += $d }
        }
        if ($end -gt 0) { $pos = [math]::Min($pos, $end) }

        $key = "$($sess.SourceAppUserModelId)|$($props.Title)|$($props.Artist)"
        if ($key -ne $st.Key) { $st.Key = $key; $st.ArtOk = $false; $st.ArtTries = 0; SetArt $null }
        if (-not $st.ArtOk -and $st.ArtTries -lt 8) {   # art often shows up a second late
            $st.ArtTries++
            $img = GetArt $props.Thumbnail
            if ($img) { SetArt $img; $st.ArtOk = $true }
        }

        $st.Title   = if ($props.Title) { $props.Title } else { 'Unknown' }
        $st.Artist  = "$($props.Artist)"
        $st.Playing = $playing
        $st.Pos     = [double]$pos
        $st.End     = [double]$end
        $st.Stamp   = [DateTime]::Now
    } catch { }
}

function Cmd($name) {
    $sess = $st.Session
    if (-not $sess) { return }
    try {
        $op = switch ($name) {
            'prev'   { $sess.TrySkipPreviousAsync() }
            'next'   { $sess.TrySkipNextAsync() }
            'toggle' { $sess.TryTogglePlayPauseAsync() }
        }
        [void]$asTask.MakeGenericMethod([bool]).Invoke($null, @($op))
    } catch { }
    if ($name -eq 'toggle') {   # flip the icon right away
        $st.Pos = CurPos; $st.Stamp = [DateTime]::Now; $st.Playing = -not $st.Playing
    }
    $st.PollSoon = $true
    $form.Invalidate()
}

# ---------- window ----------
$form = [Windows.Forms.Form]::new()
$form.FormBorderStyle = 'None'
$form.ShowInTaskbar = $false
$form.StartPosition = 'Manual'
$form.BackColor = $Col.Card
$form.Opacity = 0.96
$form.Text = 'Now Playing'
$form.ClientSize = [Drawing.Size]::new((Px 360), (Px 104))
$wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form.Location = [Drawing.Point]::new($wa.Right - $form.Width - (Px 16), $wa.Bottom - $form.Height - (Px 16))
$form.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($form, $true, $null)
$form.Region = [Drawing.Region]::new((RoundPath 0 0 $form.Width $form.Height (Px 18)))

# layout
$W = $form.ClientSize.Width; $H = $form.ClientSize.Height
$artSize = Px 76; $artX = Px 14; $artY = [int](($H - $artSize) / 2)
$tx = $artX + $artSize + (Px 14)
$tw = $W - $tx - (Px 16)
$barY = Px 62
$cy = Px 84
$mid = $tx + [int]($tw / 2)
$br = Px 15
$buttons = @(
    @{ Name = 'prev';   X = $mid - (Px 38) },
    @{ Name = 'toggle'; X = $mid },
    @{ Name = 'next';   X = $mid + (Px 38) }
)
foreach ($b in $buttons) { $b.Rect = [Drawing.Rectangle]::new($b.X - $br, $cy - $br, $br * 2, $br * 2) }

function HitBtn($pt) {
    for ($i = 0; $i -lt $buttons.Count; $i++) { if ($buttons[$i].Rect.Contains($pt)) { return $i } }
    return -1
}

$form.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic

    # border
    $edge = [Drawing.Pen]::new($Col.Edge, 1)
    $g.DrawPath($edge, (RoundPath 0.5 0.5 ($W - 1) ($H - 1) (Px 18)))
    $edge.Dispose()

    # album art
    $ap = RoundPath $artX $artY $artSize $artSize (Px 12)
    if ($st.Art) {
        $g.SetClip($ap)
        $g.DrawImage($st.Art, $artX, $artY, $artSize, $artSize)
        $g.ResetClip()
    } else {
        $bg = [Drawing.SolidBrush]::new($Col.ArtBg); $g.FillPath($bg, $ap); $bg.Dispose()
        [Windows.Forms.TextRenderer]::DrawText($g, $Glyph.Note, $fNote,
            [Drawing.Rectangle]::new($artX, $artY, $artSize, $artSize), $Col.Dim, $fCenter)
    }

    # title + artist
    [Windows.Forms.TextRenderer]::DrawText($g, $st.Title, $fTitle,
        [Drawing.Rectangle]::new($tx, (Px 10), $tw, (Px 26)), $Col.Fg, $fLeft)
    [Windows.Forms.TextRenderer]::DrawText($g, $st.Artist, $fArtist,
        [Drawing.Rectangle]::new($tx, (Px 34), $tw, (Px 18)), $Col.Dim, $fLeft)

    # progress bar
    $tp = [Drawing.Pen]::new($Col.Track, (Px 3))
    $tp.StartCap = 'Round'; $tp.EndCap = 'Round'
    $g.DrawLine($tp, $tx, $barY, $tx + $tw, $barY); $tp.Dispose()
    if ($st.End -gt 0) {
        $pos = CurPos
        $fx = $tx + $tw * ($pos / $st.End)
        if ($fx -gt $tx + 1) {
            $pp = [Drawing.Pen]::new($Col.Accent, (Px 3))
            $pp.StartCap = 'Round'; $pp.EndCap = 'Round'
            $g.DrawLine($pp, [single]$tx, [single]$barY, [single]$fx, [single]$barY); $pp.Dispose()
        }
        [Windows.Forms.TextRenderer]::DrawText($g, (Fmt $pos), $fTime,
            [Drawing.Rectangle]::new($tx, $cy - (Px 10), (Px 50), (Px 20)), $Col.Dim, $fLeft)
        [Windows.Forms.TextRenderer]::DrawText($g, (Fmt $st.End), $fTime,
            [Drawing.Rectangle]::new($tx + $tw - (Px 50), $cy - (Px 10), (Px 50), (Px 20)), $Col.Dim, $fRight)
    }

    # buttons
    $glyphs = @($Glyph.Prev, $(if ($st.Playing) { $Glyph.Pause } else { $Glyph.Play }), $Glyph.Next)
    for ($i = 0; $i -lt 3; $i++) {
        $c = if ($st.Hover -eq $i) { $Col.Accent } else { $Col.Fg }
        [Windows.Forms.TextRenderer]::DrawText($g, $glyphs[$i], $fIcon, $buttons[$i].Rect, $c, $fCenter)
    }
})

$form.Add_MouseMove({
    $h = HitBtn $_.Location
    if ($h -ne $st.Hover) {
        $st.Hover = $h
        $form.Cursor = if ($h -ge 0) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::Default }
        $form.Invalidate()
    }
})
$form.Add_MouseLeave({ if ($st.Hover -ne -1) { $st.Hover = -1; $form.Invalidate() } })
$form.Add_MouseDown({
    if ($_.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
    $h = HitBtn $_.Location
    if ($h -ge 0) { Cmd $buttons[$h].Name }
    else {
        # drag the window
        [void][NPWin]::ReleaseCapture()
        [void][NPWin]::SendMessage($form.Handle, 0xA1, [IntPtr]2, [IntPtr]::Zero)
    }
})

# right-click menu
$menu = [Windows.Forms.ContextMenuStrip]::new()
$miTop = [Windows.Forms.ToolStripMenuItem]::new('Keep on top')
$miTop.CheckOnClick = $true
$miTop.Add_Click({ $form.TopMost = $miTop.Checked })
$miClose = [Windows.Forms.ToolStripMenuItem]::new('Close')
$miClose.Add_Click({ $form.Close() })
[void]$menu.Items.Add($miTop)
[void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new())
[void]$menu.Items.Add($miClose)
$form.ContextMenuStrip = $menu

$form.Add_Load({
    # hide from Alt+Tab
    $ex = [NPWin]::GetWindowLong($form.Handle, -20)
    [void][NPWin]::SetWindowLong($form.Handle, -20, ($ex -bor 0x80))
})

$timer = [Windows.Forms.Timer]::new()
$timer.Interval = 250
$timer.Add_Tick({
    $st.Tick++
    if ($st.PollSoon -or ($st.Tick % 4 -eq 0)) { $st.PollSoon = $false; Poll }
    if (($st.Tick % 4 -eq 0) -and -not $form.TopMost) {
        # stay down on the desktop, under your normal windows
        [void][NPWin]::SetWindowPos($form.Handle, [IntPtr]1, 0, 0, 0, 0, 0x13)
    }
    $form.Invalidate()
})

$mgr = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
if (-not $mgr) { throw "Couldn't connect to Windows media controls." }
Poll
$timer.Start()
[Windows.Forms.Application]::Run($form)

} catch {
    [void][Windows.Forms.MessageBox]::Show("Now Playing hit an error:`n`n$($_.Exception.Message)`n`n$($_.InvocationInfo.PositionMessage)", 'Now Playing')
}
