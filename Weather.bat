<# : Weather.bat - just double-click this file
@echo off
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "iex (Get-Content -LiteralPath '%~f0' -Raw)"
exit /b
#>

$WidgetName = 'weather'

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

# Weather - current conditions + 3 day forecast (Open-Meteo, no account or key needed)
#   right-click: change city / refresh / keep on top / close

$form = New-Card 300 180 'TR'
$fCity    = Fnt 'Segoe UI' 9
$fTemp    = Fnt 'Segoe UI Light' 30
$fIconBig = Fnt 'Segoe UI Emoji' 26
$fIconSm  = Fnt 'Segoe UI Emoji' 12
$fDesc    = Fnt 'Segoe UI Semibold' 10
$fSmall   = Fnt 'Segoe UI' 8.5

$wx = @{ Ok = $false; Msg = 'Loading...'; Cur = $null; Daily = $null }

function Emo([int]$cp) { return [char]::ConvertFromUtf32($cp) }
function WxInfo([int]$code, [bool]$day) {
    if ($code -eq 0) { if ($day) { return @((Emo 0x2600), 'Clear') } else { return @((Emo 0x1F319), 'Clear') } }
    if ($code -in 1, 2) { return @((Emo 0x26C5), 'Partly cloudy') }
    if ($code -eq 3) { return @((Emo 0x2601), 'Cloudy') }
    if ($code -in 45, 48) { return @((Emo 0x1F32B), 'Foggy') }
    if ($code -in 51, 53, 55, 56, 57) { return @((Emo 0x1F326), 'Drizzle') }
    if ($code -in 61, 63, 65, 66, 67, 80, 81, 82) { return @((Emo 0x1F327), 'Rain') }
    if ($code -in 71, 73, 75, 77, 85, 86) { return @((Emo 0x2744), 'Snow') }
    if ($code -in 95, 96, 99) { return @((Emo 0x26C8), 'Thunderstorms') }
    return @((Emo 0x2601), 'Cloudy')
}
function Num($v) { return ([double]$v).ToString([Globalization.CultureInfo]::InvariantCulture) }

function Set-City {
    $name = [Microsoft.VisualBasic.Interaction]::InputBox('What city should the weather widget show? (just the city name)', 'Weather widget', "$($Cfg.City)")
    $name = "$name".Split(',')[0].Trim()
    if (-not $name) { return }
    try {
        $r = Invoke-RestMethod -TimeoutSec 10 -Uri ("https://geocoding-api.open-meteo.com/v1/search?count=1&language=en&format=json&name=" + [uri]::EscapeDataString($name))
        if (-not $r.results) { [void][Windows.Forms.MessageBox]::Show("Couldn't find '$name'. Try another spelling.", 'Weather widget'); return }
        $p = $r.results[0]
        $Cfg.City = $p.name; $Cfg.Lat = [double]$p.latitude; $Cfg.Lon = [double]$p.longitude
        Save-Cfg
    } catch {
        [void][Windows.Forms.MessageBox]::Show("Couldn't look up that city. Check your internet.", 'Weather widget')
    }
}

function Refresh-Weather {
    if ($null -eq $Cfg.Lat) { $wx.Ok = $false; $wx.Msg = 'Right-click > Change city to set your location.'; $form.Invalidate(); return }
    try {
        $u = "https://api.open-meteo.com/v1/forecast?latitude=$(Num $Cfg.Lat)&longitude=$(Num $Cfg.Lon)" +
             "&current=temperature_2m,apparent_temperature,weather_code,is_day,relative_humidity_2m,wind_speed_10m" +
             "&daily=weather_code,temperature_2m_max,temperature_2m_min" +
             "&temperature_unit=fahrenheit&wind_speed_unit=mph&timezone=auto&forecast_days=3"
        $d = Invoke-RestMethod -TimeoutSec 10 -Uri $u
        $wx.Cur = $d.current; $wx.Daily = $d.daily; $wx.Ok = $true
    } catch {
        if (-not $wx.Ok) { $wx.Msg = "Can't reach the weather service right now." }
    }
    $form.Invalidate()
}

$form.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    Draw-Border $g
    $W = $form.ClientSize.Width
    $place = if ($Cfg.City) { $Cfg.City } else { 'Weather' }
    Txt $g $place $fCity (Px 16) (Px 10) ($W - (Px 32)) (Px 18) $Col.Dim $fLeft

    if (-not $wx.Ok) {
        Txt $g $wx.Msg $fCity (Px 16) (Px 40) ($W - (Px 32)) (Px 60) $Col.Fg $fWrap
        return
    }

    $c = $wx.Cur
    $info = WxInfo ([int]$c.weather_code) ($c.is_day -eq 1)
    Txt $g ("{0}{1}" -f [math]::Round([double]$c.temperature_2m), $Deg) $fTemp (Px 12) (Px 26) (Px 150) (Px 52) $Col.Fg $fLeft
    Txt $g $info[0] $fIconBig ($W - (Px 86)) (Px 22) (Px 70) (Px 60) $Col.Fg $fCenter
    Txt $g $info[1] $fDesc (Px 16) (Px 78) ($W - (Px 32)) (Px 20) $Col.Fg $fLeft
    $sub = "Feels {0}{1}    Humidity {2}%    Wind {3} mph" -f [math]::Round([double]$c.apparent_temperature), $Deg,
        [math]::Round([double]$c.relative_humidity_2m), [math]::Round([double]$c.wind_speed_10m)
    Txt $g $sub $fSmall (Px 16) (Px 98) ($W - (Px 32)) (Px 18) $Col.Dim $fLeft

    $pen = [Drawing.Pen]::new($Col.Edge, 1)
    $g.DrawLine($pen, (Px 16), (Px 124), ($W - (Px 16)), (Px 124))
    $pen.Dispose()

    $d = $wx.Daily
    $colW = [int](($W - (Px 32)) / 3)
    for ($i = 0; $i -lt 3; $i++) {
        $x = (Px 16) + $colW * $i
        $name = if ($i -eq 0) { 'Today' } else { ([datetime]::ParseExact([string]$d.time[$i], 'yyyy-MM-dd', $null)).ToString('ddd') }
        Txt $g $name $fSmall $x (Px 130) $colW (Px 16) $Col.Dim $fLeft
        $di = WxInfo ([int]$d.weather_code[$i]) $true
        Txt $g $di[0] $fIconSm $x (Px 148) (Px 22) (Px 22) $Col.Fg $fCenter
        $hl = "{0}{2} / {1}{2}" -f [math]::Round([double]$d.temperature_2m_max[$i]), [math]::Round([double]$d.temperature_2m_min[$i]), $Deg
        Txt $g $hl $fSmall ($x + (Px 26)) (Px 148) ($colW - (Px 26)) (Px 22) $Col.Fg $fLeft
    }
})

$form.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { Start-Drag } })

Set-Menu @(
    (New-MenuItem 'Change city...' { Set-City; Refresh-Weather }),
    (New-MenuItem 'Refresh now' { Refresh-Weather })
)

$refresh = [Windows.Forms.Timer]::new()
$refresh.Interval = 10 * 60 * 1000   # every 10 minutes
$refresh.Add_Tick({ Refresh-Weather })

$form.Add_Shown({
    if ($null -eq $Cfg.Lat) { Set-City }
    Refresh-Weather
    $refresh.Start()
})

Run-Card

} catch {
    [void][Windows.Forms.MessageBox]::Show("The $WidgetName widget hit an error:`n`n$($_.Exception.Message)`n`n$($_.InvocationInfo.PositionMessage)", "$WidgetName widget")
}
