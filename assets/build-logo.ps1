Add-Type -AssemblyName System.Drawing
$workspace = Split-Path $PSScriptRoot -Parent
$images = Join-Path $workspace 'materials/glink'
$icons = Join-Path $workspace 'setup/assets'
New-Item -ItemType Directory -Force $images,$icons | Out-Null
$entries = [Collections.Generic.List[object]]::new()
foreach ($size in 16,24,32,48,64,128,256) {
    $bitmap = [Drawing.Bitmap]::new($size, $size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $drawing = [Drawing.Graphics]::FromImage($bitmap)
    $drawing.SmoothingMode = 'AntiAlias'
    $drawing.TextRenderingHint = 'AntiAliasGridFit'
    $drawing.ScaleTransform($size / 128.0, $size / 128.0)
    $plate = [Drawing.Drawing2D.GraphicsPath]::new()
    $plate.AddArc(3,3,27,27,180,90)
    $plate.AddArc(98,3,27,27,270,90)
    $plate.AddArc(98,98,27,27,0,90)
    $plate.AddArc(3,98,27,27,90,90)
    $plate.CloseFigure()
    $blue = [Drawing.Drawing2D.LinearGradientBrush]::new([Drawing.Rectangle]::new(0,0,128,128),
        [Drawing.Color]::FromArgb(115,197,250), [Drawing.Color]::FromArgb(21,83,154), 90.0)
    $drawing.FillPath($blue, $plate)
    $drawing.SetClip($plate)
    $shine = [Drawing.Drawing2D.LinearGradientBrush]::new([Drawing.Rectangle]::new(4,4,120,61),
        [Drawing.Color]::FromArgb(180,255,255,255), [Drawing.Color]::FromArgb(40,255,255,255), 90.0)
    $drawing.FillEllipse($shine, -22, -25, 175, 88)
    $drawing.ResetClip()
    $border = [Drawing.Pen]::new([Drawing.Color]::FromArgb(21,79,139), 2)
    $drawing.DrawPath($border, $plate)
    $pen = [Drawing.Pen]::new([Drawing.Color]::White, 7)
    $pen.StartCap = 'Round'
    $pen.EndCap = 'Round'
    $font = [Drawing.Font]::new('Segoe UI', 75, 'Bold', 'Pixel')
    $drawing.DrawString('g', $font, [Drawing.Brushes]::White, 1, 20)
    $drawing.TranslateTransform(94,67)
    $drawing.RotateTransform(36)
    $drawing.DrawArc($pen, -9,-28,18,28,30,300)
    $drawing.DrawArc($pen, -9,0,18,28,210,300)
    $drawing.DrawLine($pen, 0,-9,0,9)
    foreach ($resource in $font,$pen,$border,$shine,$blue,$plate,$drawing) { $resource.Dispose() }
    $stream = [IO.MemoryStream]::new()
    $bitmap.Save($stream, [Drawing.Imaging.ImageFormat]::Png)
    $bytes = $stream.ToArray()
    if ($size -eq 256) { [IO.File]::WriteAllBytes((Join-Path $images 'logo.png'), $bytes) }
    $entries.Add(@{ Size = $size; Bytes = $bytes })
    $stream.Dispose()
    $bitmap.Dispose()
}
$file = [IO.File]::Create((Join-Path $icons 'glink.ico'))
$writer = [IO.BinaryWriter]::new($file)
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$entries.Count)
    $offset = 6 + 16 * $entries.Count
    foreach ($entry in $entries) {
        $dimension = [byte]($entry.Size % 256)
        $writer.Write($dimension)
        $writer.Write($dimension)
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([uint32]$entry.Bytes.Length)
        $writer.Write([uint32]$offset)
        $offset += $entry.Bytes.Length
    }
    foreach ($entry in $entries) { $writer.Write([byte[]]$entry.Bytes) }
} finally { $writer.Dispose() }
