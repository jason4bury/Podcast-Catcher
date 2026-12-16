<#
.SYNOPSIS
    Draws Podcast Catcher's icon: a white microphone with sound waves on a solid rounded tile in the app's colour.

.DESCRIPTION
    Writes assets\Podcast-Catcher.ico (16, 20, 24, 32, 40, 48, 64 and 256 pixels, each drawn at its own size so
    small ones stay sharp) and assets\Podcast-Catcher.png (256 pixels, for the README and About box). The tile
    fills the whole square, so the taskbar icon is full size and solid. Run it again with -Colour when the app's
    colour changes ($script:AccentColour in src\Podcast-Catcher.ps1).

.EXAMPLE
    .\tools\Make-Icon.ps1 -Colour '#0F6E8C'

.NOTES
    Copyright (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
#>

#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^#[0-9A-Fa-f]{6}$')][string]$Colour = '#0F6E8C',
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
if (-not $OutDir) { $OutDir = Join-Path (Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)) 'assets' }
Add-Type -AssemblyName System.Drawing

function New-RoundRect([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    if ($R -le 0.5) { $p.AddRectangle((New-Object Drawing.RectangleF $X, $Y, $W, $H)); return $p }
    $d = 2 * $R
    $p.AddArc($X, $Y, $d, $d, 180, 90); $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90); $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90); $p.CloseFigure()
    return $p
}

function New-IconImage([int]$Size) {
    $bmp = New-Object Drawing.Bitmap $Size, $Size, ([Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'; $g.PixelOffsetMode = 'HighQuality'
    $g.Clear([Drawing.Color]::Transparent)
    $s = [single]$Size
    $base = [Drawing.ColorTranslator]::FromHtml($Colour)
    $top  = [Drawing.Color]::FromArgb(255, [Math]::Min(255, $base.R + 34), [Math]::Min(255, $base.G + 34), [Math]::Min(255, $base.B + 34))
    $small = $Size -le 24

    # The tile: the whole square, rounded corners (less rounded when tiny, so the corners stay filled).
    $r = if ($small) { $s * 0.16 } else { $s * 0.2 }
    $brush = New-Object Drawing.Drawing2D.LinearGradientBrush (New-Object Drawing.RectangleF 0, 0, $s, $s), $top, $base, 90.0
    $g.FillPath($brush, (New-RoundRect 0 0 $s $s $r))

    $white = [Drawing.Brushes]::White
    $cx = $s * 0.5

    # The microphone's head: a tall white capsule.
    $mw = if ($small) { $s * 0.30 } else { $s * 0.24 }
    $mh = if ($small) { $s * 0.44 } else { $s * 0.40 }
    $my = if ($small) { $s * 0.12 } else { $s * 0.13 }
    $g.FillPath($white, (New-RoundRect ([single]($cx - $mw / 2)) ([single]$my) ([single]$mw) ([single]$mh) ([single]($mw / 2))))

    # Grille lines across the head, in the tile's colour (big sizes only).
    if ($Size -ge 40) {
        $gp = New-Object Drawing.Pen $base, ([single][Math]::Max(1, $s * 0.018))
        for ($i = 1; $i -le 3; $i++) {
            $ly = $my + $mh * (0.22 + 0.14 * $i)
            $g.DrawLine($gp, [single]($cx - $mw * 0.28), [single]$ly, [single]($cx + $mw * 0.28), [single]$ly)
        }
    }

    # The holder: a U round the bottom of the head, the stem and the foot.
    $lw = if ($small) { [Math]::Max(1.6, $s * 0.09) } else { $s * 0.055 }
    $pen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]$lw)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $uw = $mw + $s * 0.16
    $uTop = $my + $mh * 0.42
    $uh = $mh * 0.78
    $g.DrawArc($pen, [single]($cx - $uw / 2), [single]($uTop - $uh / 2 + $mh * 0.12), [single]$uw, [single]$uh, 0, 180)
    $stemTop = $uTop + $mh * 0.12 + $uh / 2
    $foot = if ($small) { $s * 0.86 } else { $s * 0.84 }
    $g.DrawLine($pen, [single]$cx, [single]$stemTop, [single]$cx, [single]$foot)
    $fw = if ($small) { $s * 0.34 } else { $s * 0.26 }
    $g.DrawLine($pen, [single]($cx - $fw / 2), [single]$foot, [single]($cx + $fw / 2), [single]$foot)

    # Sound waves either side: one arc when small, two when big.
    $wy = $my + $mh * 0.45
    $waves = if ($Size -ge 32) { 2 } else { 1 }
    $wpen = New-Object Drawing.Pen ([Drawing.Color]::White), ([single]$lw)
    $wpen.StartCap = 'Round'; $wpen.EndCap = 'Round'
    for ($i = 1; $i -le $waves; $i++) {
        $wr = $uw / 2 + $s * (0.09 + 0.085 * ($i - 1))
        if ($small) { $wr = $uw / 2 + $s * 0.11 }
        $rect = New-Object Drawing.RectangleF ([single]($cx - $wr)), ([single]($wy - $wr)), ([single](2 * $wr)), ([single](2 * $wr))
        $sweep = if ($small) { 70 } else { 56 }
        $g.DrawArc($wpen, $rect, [single](180 - $sweep / 2), [single]$sweep)
        $g.DrawArc($wpen, $rect, [single](-$sweep / 2), [single]$sweep)
    }
    $g.Dispose()
    return $bmp
}

$sizes = 16, 20, 24, 32, 40, 48, 64, 256
$pngs = foreach ($sz in $sizes) {
    $img = New-IconImage $sz
    $ms = New-Object IO.MemoryStream
    $img.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    if ($sz -eq 256) { $img.Save((Join-Path $OutDir 'Podcast-Catcher.png'), [Drawing.Imaging.ImageFormat]::Png) }
    $img.Dispose()
    , $ms.ToArray()
}
# An .ico with a PNG for every size (Windows Vista and later read these).
$out = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter $out
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $pngs[$i].Length
    $bw.Write([byte]($sz % 256)); $bw.Write([byte]($sz % 256)); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$len); $bw.Write([uint32]$offset)
    $offset += $len
}
foreach ($pn in $pngs) { $bw.Write($pn) }
$bw.Flush()
[IO.File]::WriteAllBytes((Join-Path $OutDir 'Podcast-Catcher.ico'), $out.ToArray())
Write-Output "Podcast-Catcher.ico ($($sizes -join ', ') px) and Podcast-Catcher.png in $OutDir, colour $Colour"
