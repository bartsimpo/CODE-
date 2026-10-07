<# : Discord.bat - just double-click this file
@echo off
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "iex (Get-Content -LiteralPath '%~f0' -Raw)"
exit /b
#>

$WidgetName = 'discord'

Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
$ErrorActionPreference = 'Stop'

try {
# only one copy of each widget at a time
$Mutex = [Threading.Mutex]::new($false, "DesktopWidget_$WidgetName")
if (-not $Mutex.WaitOne(0)) { [Environment]::Exit(0) }

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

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

# ---------- shared look ----------
$gTmp = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $Scale = $gTmp.DpiX / 96; $gTmp.Dispose()
function Px([double]$v) { [int][math]::Round($v * $Scale) }

$Col = @{
    Card    = [Drawing.Color]::FromArgb(20, 20, 24)
    Edge    = [Drawing.Color]::FromArgb(43, 43, 51)
    Fg      = [Drawing.Color]::FromArgb(244, 244, 245)
    Dim     = [Drawing.Color]::FromArgb(154, 154, 163)
    Accent  = [Drawing.Color]::FromArgb(255, 78, 69)
    Soft    = [Drawing.Color]::FromArgb(38, 38, 45)
    Green   = [Drawing.Color]::FromArgb(35, 165, 90)
    Yellow  = [Drawing.Color]::FromArgb(240, 178, 50)
    Red     = [Drawing.Color]::FromArgb(242, 63, 67)
    Blurple = [Drawing.Color]::FromArgb(88, 101, 242)
    BlurpleHi = [Drawing.Color]::FromArgb(110, 122, 250)
}
$Deg = [string][char]0xB0
function Fnt([string]$name, [single]$size) { return [Drawing.Font]::new($name, $size) }

$TF = [Windows.Forms.TextFormatFlags]
$fLeft   = $TF::Left -bor $TF::VerticalCenter -bor $TF::SingleLine -bor $TF::EndEllipsis -bor $TF::NoPrefix -bor $TF::NoPadding
$fRight  = $TF::Right -bor $TF::VerticalCenter -bor $TF::SingleLine -bor $TF::EndEllipsis -bor $TF::NoPrefix -bor $TF::NoPadding
$fCenter = $TF::HorizontalCenter -bor $TF::VerticalCenter -bor $TF::SingleLine -bor $TF::NoPrefix -bor $TF::NoPadding
$fWrap   = $TF::Left -bor $TF::Top -bor $TF::WordBreak -bor $TF::NoPrefix -bor $TF::NoPadding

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
function Txt($g, $text, $font, $x, $y, $w, $h, $color, $flags) {
    [Windows.Forms.TextRenderer]::DrawText($g, [string]$text, $font,
        [Drawing.Rectangle]::new([int]$x, [int]$y, [int]$w, [int]$h), $color, $flags)
}
function Fill-Circle($g, $color, $cx, $cy, $r) {
    $b = [Drawing.SolidBrush]::new($color)
    $g.FillEllipse($b, [single]($cx - $r), [single]($cy - $r), [single]($r * 2), [single]($r * 2))
    $b.Dispose()
}
function Draw-Border($g) {
    $pen = [Drawing.Pen]::new($Col.Edge, 1)
    $g.DrawPath($pen, (RoundPath 0.5 0.5 ($form.ClientSize.Width - 1) ($form.ClientSize.Height - 1) (Px 18)))
    $pen.Dispose()
}

# ---------- settings (saved in %APPDATA%\DesktopWidgets) ----------
$DataDir = Join-Path $env:APPDATA 'DesktopWidgets'
[void](New-Item -ItemType Directory -Force -Path $DataDir)
$CfgPath = Join-Path $DataDir "$WidgetName.json"
$Cfg = @{}
if (Test-Path -LiteralPath $CfgPath) {
    try { (Get-Content -LiteralPath $CfgPath -Raw | ConvertFrom-Json).psobject.Properties | ForEach-Object { $Cfg[$_.Name] = $_.Value } } catch { }
}
function Save-Cfg { try { $Cfg | ConvertTo-Json | Set-Content -LiteralPath $CfgPath -Encoding UTF8 } catch { } }

# ---------- card window ----------
function Set-Region($f) { $f.Region = [Drawing.Region]::new((RoundPath 0 0 $f.Width $f.Height (Px 18))) }

function New-Card([int]$w, [int]$h, [string]$spot) {
    $f = [Windows.Forms.Form]::new()
    $f.FormBorderStyle = 'None'
    $f.ShowInTaskbar = $false
    $f.StartPosition = 'Manual'
    $f.BackColor = $Col.Card
    $f.Opacity = 0.96
    $f.Text = $WidgetName
    $f.ClientSize = [Drawing.Size]::new((Px $w), (Px $h))
    $f.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($f, $true, $null)

    # default spot on the right side of the screen, unless it was moved before
    $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $gap = Px 16
    $x = $wa.Right - $f.Width - $gap
    $y = switch ($spot) {
        'TR'  { $wa.Top + $gap }
        'TR2' { $wa.Top + $gap + (Px 192) }
        'BR2' { $wa.Bottom - $f.Height - $gap - (Px 116) }
        default { $wa.Bottom - $f.Height - $gap }
    }
    if ($Cfg.ContainsKey('X') -and $Cfg.ContainsKey('Y')) {
        $pt = [Drawing.Point]::new([int]$Cfg.X + 20, [int]$Cfg.Y + 20)
        foreach ($s in [Windows.Forms.Screen]::AllScreens) {
            if ($s.WorkingArea.Contains($pt)) { $x = [int]$Cfg.X; $y = [int]$Cfg.Y; break }
        }
    }
    $f.Location = [Drawing.Point]::new($x, $y)
    Set-Region $f
    $f.TopMost = [bool]$Cfg.OnTop

    $f.Add_Load({
        # hide from Alt+Tab
        $ex = [NPWin]::GetWindowLong($form.Handle, -20)
        [void][NPWin]::SetWindowLong($form.Handle, -20, ($ex -bor 0x80))
    })
    $f.Add_ResizeEnd({ $Cfg.X = $form.Left; $Cfg.Y = $form.Top; Save-Cfg })   # remember where you dragged it
    return ,$f
}

function Start-Drag {
    [void][NPWin]::ReleaseCapture()
    [void][NPWin]::SendMessage($form.Handle, 0xA1, [IntPtr]2, [IntPtr]::Zero)
}

function New-MenuItem([string]$text, [scriptblock]$onClick) {
    $i = [Windows.Forms.ToolStripMenuItem]::new($text)
    $i.Add_Click($onClick)
    return ,$i
}

function Set-Menu([object[]]$extra) {
    $menu = [Windows.Forms.ContextMenuStrip]::new()
    foreach ($it in $extra) { [void]$menu.Items.Add($it) }
    if ($extra.Count) { [void]$menu.Items.Add([Windows.Forms.ToolStripSeparator]::new()) }
    $top = New-MenuItem 'Keep on top' { $form.TopMost = $this.Checked; $Cfg.OnTop = $this.Checked; Save-Cfg }
    $top.CheckOnClick = $true
    $top.Checked = $form.TopMost
    [void]$menu.Items.Add($top)
    [void]$menu.Items.Add((New-MenuItem 'Close' { $form.Close() }))
    $form.ContextMenuStrip = $menu
}

# stay down on the desktop, under your normal windows
$sinkTimer = [Windows.Forms.Timer]::new()
$sinkTimer.Interval = 1000
$sinkTimer.Add_Tick({
    if (-not $form.TopMost -and -not $form.ContainsFocus) {
        [void][NPWin]::SetWindowPos($form.Handle, [IntPtr]1, 0, 0, 0, 0, 0x13)
    }
})
function Run-Card { $sinkTimer.Start(); [Windows.Forms.Application]::Run($form) }

# ===================== widget =====================

# Discord - live status card for a Discord server: who's online, who's in voice,
# what they're playing, and a Join button. Uses Discord's public server widget,
# so no bot or login needed (a server admin has to turn the widget on).
#   right-click: change server / refresh / keep on top / close

$form = New-Card 280 100 'TR2'
$fName  = Fnt 'Segoe UI Semibold' 11
$fSmall = Fnt 'Segoe UI' 9
$fTiny  = Fnt 'Segoe UI' 8
$fGlyph = Fnt 'Segoe MDL2 Assets' 9
$fBtn   = Fnt 'Segoe UI Semibold' 9
$VoiceGlyph = [string][char]0xE767

$dc = @{ Ok = $false; Msg = 'Loading...'; Data = $null; Avatars = @{}; Rows = @(); JoinRect = [Drawing.Rectangle]::Empty; Hover = $false }

function Set-Server {
    $msg = "Paste your Discord server ID.`n`n1. Open Server Settings > Widget`n2. Turn on 'Enable Server Widget'`n3. Copy the Server ID from that page"
    $v = [Microsoft.VisualBasic.Interaction]::InputBox($msg, 'Discord widget', "$($Cfg.ServerId)")
    $v = "$v" -replace '\D', ''
    if ($v) { $Cfg.ServerId = $v; Save-Cfg; $dc.Avatars = @{}; $dc.Ok = $false; $dc.Msg = 'Loading...' }
}

function Status-Color($s) {
    switch ("$s") { 'idle' { return $Col.Yellow } 'dnd' { return $Col.Red } default { return $Col.Green } }
}

function Circle-Avatar([byte[]]$bytes) {
    $ms = [IO.MemoryStream]::new($bytes)
    $src = [Drawing.Image]::FromStream($ms)
    $n = 64
    $scaled = [Drawing.Bitmap]::new($src, $n, $n)
    $out = [Drawing.Bitmap]::new($n, $n)
    $g = [Drawing.Graphics]::FromImage($out)
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $brush = [Drawing.TextureBrush]::new($scaled)
    $g.FillEllipse($brush, 0, 0, $n - 1, $n - 1)
    $brush.Dispose(); $g.Dispose(); $scaled.Dispose(); $src.Dispose()
    return ,$out
}

function Add-Row($rows, $row) { [void]$rows.Add($row) }

function Build-Rows {
    $rows = [Collections.ArrayList]::new()
    $y = Px 64
    $W = $form.ClientSize.Width
    $dc.JoinRect = [Drawing.Rectangle]::Empty
    if ($dc.Ok) {
        $d = $dc.Data
        if ($d.instant_invite) { $dc.JoinRect = [Drawing.Rectangle]::new($W - (Px 76), (Px 16), (Px 60), (Px 28)) }
        $members = @($d.members)

        # voice channels that have people in them
        $inVoice = @{}
        foreach ($m in $members) {
            if ($m.channel_id) {
                if (-not $inVoice.ContainsKey([string]$m.channel_id)) { $inVoice[[string]$m.channel_id] = [Collections.ArrayList]::new() }
                [void]$inVoice[[string]$m.channel_id].Add($m)
            }
        }
        foreach ($ch in (@($d.channels) | Sort-Object { [int]$_.position })) {
            $list = $inVoice[[string]$ch.id]
            if ($list) {
                Add-Row $rows @{ T = 'chan'; Text = $ch.name; Y = $y }; $y += Px 22
                foreach ($m in $list) { Add-Row $rows @{ T = 'mem'; M = $m; Y = $y; X = (Px 36) }; $y += Px 26 }
                $y += Px 4
            }
        }

        # everyone else who's online
        $others = @($members | Where-Object { -not $_.channel_id })
        if ($others.Count) {
            Add-Row $rows @{ T = 'head'; Text = 'ONLINE'; Y = $y }; $y += Px 20
            $show = [math]::Min($others.Count, 8)
            for ($i = 0; $i -lt $show; $i++) { Add-Row $rows @{ T = 'mem'; M = $others[$i]; Y = $y; X = (Px 16) }; $y += Px 26 }
            if ($others.Count -gt $show) { Add-Row $rows @{ T = 'head'; Text = "+$($others.Count - $show) more"; Y = $y }; $y += Px 20 }
        }
        if (-not $rows.Count) { Add-Row $rows @{ T = 'head'; Text = 'Nobody online right now'; Y = $y }; $y += Px 20 }
    } else {
        Add-Row $rows @{ T = 'msg'; Text = $dc.Msg; Y = (Px 40) }
        $y = (Px 40) + (Px 48)
    }
    $dc.Rows = $rows
    $form.ClientSize = [Drawing.Size]::new($W, $y + (Px 8))
    Set-Region $form
    $form.Invalidate()
}

function Refresh-Discord {
    if (-not $Cfg.ServerId) {
        $dc.Ok = $false; $dc.Msg = 'Right-click > Change server to pick your Discord server.'
        Build-Rows; return
    }
    $wc = [Net.WebClient]::new()
    $wc.Headers['User-Agent'] = 'DesktopWidgets/1.0'
    $wc.Encoding = [Text.Encoding]::UTF8
    try {
        $json = $wc.DownloadString("https://discord.com/api/guilds/$($Cfg.ServerId)/widget.json")
        $dc.Data = $json | ConvertFrom-Json
        $dc.Ok = $true
    } catch {
        $ex = $_.Exception
        while ($ex -and -not ($ex -is [Net.WebException])) { $ex = $ex.InnerException }
        $code = 0
        if ($ex -and $ex.Response) { $code = [int]$ex.Response.StatusCode }
        if (-not $dc.Ok -or $code) {
            $dc.Ok = $false
            $dc.Msg = switch ($code) {
                403 { "This server's widget is turned off. A server admin can turn it on in Server Settings > Widget." }
                { $_ -in 400, 404 } { "Couldn't find that server. Right-click > Change server and check the ID." }
                default { "Can't reach Discord right now." }
            }
        }
    }
    Build-Rows

    # grab avatars for anyone shown
    foreach ($r in $dc.Rows) {
        if ($r.T -ne 'mem') { continue }
        $url = [string]$r.M.avatar_url
        if (-not $url -or $dc.Avatars.ContainsKey($url)) { continue }
        try { $dc.Avatars[$url] = Circle-Avatar $wc.DownloadData($url) } catch { $dc.Avatars[$url] = $null }
    }
    $wc.Dispose()
    $form.Invalidate()
}

$form.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    Draw-Border $g
    $W = $form.ClientSize.Width

    if ($dc.Ok) {
        $d = $dc.Data
        Txt $g $d.name $fName (Px 16) (Px 12) ($W - (Px 104)) (Px 24) $Col.Fg $fLeft
        Fill-Circle $g $Col.Green (Px 20) (Px 46) (Px 4)
        Txt $g "$($d.presence_count) online" $fSmall (Px 30) (Px 37) (Px 160) (Px 18) $Col.Dim $fLeft
        if (-not $dc.JoinRect.IsEmpty) {
            $jr = $dc.JoinRect
            $b = [Drawing.SolidBrush]::new($(if ($dc.Hover) { $Col.BlurpleHi } else { $Col.Blurple }))
            $g.FillPath($b, (RoundPath $jr.X $jr.Y $jr.Width $jr.Height (Px 8)))
            $b.Dispose()
            Txt $g 'Join' $fBtn $jr.X $jr.Y $jr.Width $jr.Height ([Drawing.Color]::White) $fCenter
        }
        $pen = [Drawing.Pen]::new($Col.Edge, 1)
        $g.DrawLine($pen, (Px 16), (Px 58), ($W - (Px 16)), (Px 58))
        $pen.Dispose()
    } else {
        Txt $g 'Discord' $fName (Px 16) (Px 12) ($W - (Px 32)) (Px 24) $Col.Fg $fLeft
    }

    foreach ($r in $dc.Rows) {
        $y = $r.Y
        switch ($r.T) {
            'chan' {
                Txt $g $VoiceGlyph $fGlyph (Px 16) $y (Px 16) (Px 20) $Col.Dim $fCenter
                Txt $g $r.Text $fSmall (Px 36) $y ($W - (Px 52)) (Px 20) $Col.Dim $fLeft
            }
            'head' { Txt $g $r.Text $fTiny (Px 16) $y ($W - (Px 32)) (Px 18) $Col.Dim $fLeft }
            'msg'  { Txt $g $r.Text $fSmall (Px 16) $y ($W - (Px 32)) (Px 46) $Col.Fg $fWrap }
            'mem' {
                $m = $r.M; $x = $r.X; $a = Px 22
                $img = $null
                if ($m.avatar_url) { $img = $dc.Avatars[[string]$m.avatar_url] }
                if ($img) { $g.DrawImage($img, $x, $y + (Px 2), $a, $a) }
                else {
                    Fill-Circle $g $Col.Soft ($x + $a / 2) ($y + (Px 2) + $a / 2) ($a / 2)
                    $initial = if ($m.username) { ([string]$m.username).Substring(0, 1).ToUpper() } else { '?' }
                    Txt $g $initial $fTiny $x ($y + (Px 2)) $a $a $Col.Fg $fCenter
                }
                Fill-Circle $g $Col.Card ($x + $a - (Px 3)) ($y + $a - (Px 1)) (Px 5)
                Fill-Circle $g (Status-Color $m.status) ($x + $a - (Px 3)) ($y + $a - (Px 1)) (Px 3.5)

                $nameX = $x + $a + (Px 8)
                $avail = $W - $nameX - (Px 16)
                if ($m.game -and $m.game.name) {
                    $nameW = [int]($avail * 0.5)
                    Txt $g $m.username $fSmall $nameX $y $nameW (Px 26) $Col.Fg $fLeft
                    Txt $g $m.game.name $fTiny ($nameX + $nameW + (Px 6)) $y ($avail - $nameW - (Px 6)) (Px 26) $Col.Dim $fRight
                } else {
                    Txt $g $m.username $fSmall $nameX $y $avail (Px 26) $Col.Fg $fLeft
                }
            }
        }
    }
})

$form.Add_MouseMove({
    $h = (-not $dc.JoinRect.IsEmpty) -and $dc.JoinRect.Contains($_.Location)
    if ($h -ne $dc.Hover) {
        $dc.Hover = $h
        $form.Cursor = if ($h) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::Default }
        $form.Invalidate()
    }
})
$form.Add_MouseLeave({ if ($dc.Hover) { $dc.Hover = $false; $form.Invalidate() } })
$form.Add_MouseDown({
    if ($_.Button -ne [Windows.Forms.MouseButtons]::Left) { return }
    if ((-not $dc.JoinRect.IsEmpty) -and $dc.JoinRect.Contains($_.Location)) {
        try { Start-Process ([string]$dc.Data.instant_invite) } catch { }
    } else { Start-Drag }
})

Set-Menu @(
    (New-MenuItem 'Change server...' { Set-Server; Refresh-Discord }),
    (New-MenuItem 'Refresh now' { Refresh-Discord })
)

$refresh = [Windows.Forms.Timer]::new()
$refresh.Interval = 60 * 1000   # every minute
$refresh.Add_Tick({ Refresh-Discord })

$form.Add_Shown({
    if (-not $Cfg.ServerId) { Set-Server }
    Refresh-Discord
    $refresh.Start()
})

Run-Card

} catch {
    [void][Windows.Forms.MessageBox]::Show("The $WidgetName widget hit an error:`n`n$($_.Exception.Message)`n`n$($_.InvocationInfo.PositionMessage)", "$WidgetName widget")
}
