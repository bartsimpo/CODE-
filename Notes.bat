<# : Notes.bat - just double-click this file
@echo off
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -Command "iex (Get-Content -LiteralPath '%~f0' -Raw)"
exit /b
#>

$WidgetName = 'notes'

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

# Quick Notes - a sticky note on your desktop that saves as you type
#   drag the top bar to move, right-click the top bar for options

$form = New-Card 300 240 'BR2'
$fHead = Fnt 'Segoe UI Semibold' 9
$fTiny = Fnt 'Segoe UI' 8
$NotesPath = Join-Path $DataDir 'notes.txt'

$tb = [Windows.Forms.TextBox]::new()
$tb.Multiline = $true
$tb.WordWrap = $true
$tb.AcceptsTab = $true
$tb.BorderStyle = 'None'
$tb.BackColor = $Col.Card
$tb.ForeColor = $Col.Fg
$tb.Font = Fnt 'Segoe UI' 10
$tb.Location = [Drawing.Point]::new((Px 16), (Px 34))
$tb.Size = [Drawing.Size]::new($form.ClientSize.Width - (Px 32), $form.ClientSize.Height - (Px 34) - (Px 14))
if (Test-Path -LiteralPath $NotesPath) { $tb.Text = [IO.File]::ReadAllText($NotesPath) }
$form.Controls.Add($tb)
$tb.SelectionStart = $tb.TextLength

$nt = @{ Dirty = $false; SaveAt = [DateTime]::MinValue }

function Save-Notes {
    if (-not $nt.Dirty) { return }
    try {
        [IO.File]::WriteAllText($NotesPath, $tb.Text, [Text.UTF8Encoding]::new($false))
        $nt.Dirty = $false
    } catch { }
    $form.Invalidate()
}

$tb.Add_TextChanged({
    $wasDirty = $nt.Dirty
    $nt.Dirty = $true
    $nt.SaveAt = [DateTime]::Now.AddMilliseconds(700)
    if (-not $wasDirty) { $form.Invalidate() }
})
$tb.Add_KeyDown({
    # Ctrl+A select all (plain TextBoxes don't do this by themselves)
    if ($_.Control -and $_.KeyCode -eq [Windows.Forms.Keys]::A) { $tb.SelectAll(); $_.SuppressKeyPress = $true }
})

$form.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = [Drawing.Drawing2D.SmoothingMode]::AntiAlias
    Draw-Border $g
    $W = $form.ClientSize.Width
    Txt $g 'Notes' $fHead (Px 16) (Px 8) (Px 120) (Px 20) $Col.Dim $fLeft
    $status = if ($nt.Dirty) { 'saving...' } else { 'saved' }
    Txt $g $status $fTiny ($W - (Px 116)) (Px 8) (Px 100) (Px 20) $Col.Dim $fRight
    $pen = [Drawing.Pen]::new($Col.Edge, 1)
    $g.DrawLine($pen, (Px 16), (Px 28), ($W - (Px 16)), (Px 28))
    $pen.Dispose()
})

$form.Add_MouseDown({ if ($_.Button -eq [Windows.Forms.MouseButtons]::Left) { Start-Drag } })

Set-Menu @(
    (New-MenuItem 'Open notes file' { Save-Notes; Start-Process notepad.exe $NotesPath }),
    (New-MenuItem 'Clear all' {
        $r = [Windows.Forms.MessageBox]::Show('Clear all notes?', 'Notes', 'YesNo')
        if ($r -eq 'Yes') { $tb.Clear(); $nt.Dirty = $true; Save-Notes }
    })
)

$saveTimer = [Windows.Forms.Timer]::new()
$saveTimer.Interval = 300
$saveTimer.Add_Tick({ if ($nt.Dirty -and [DateTime]::Now -ge $nt.SaveAt) { Save-Notes } })
$saveTimer.Start()
$form.Add_FormClosing({ Save-Notes })
$form.Add_Deactivate({ Save-Notes })

Run-Card

} catch {
    [void][Windows.Forms.MessageBox]::Show("The $WidgetName widget hit an error:`n`n$($_.Exception.Message)`n`n$($_.InvocationInfo.PositionMessage)", "$WidgetName widget")
}
