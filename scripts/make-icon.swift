// Draws app/AppIcon.icns from the icon drawing. Run from the repository root after changing it:
//   swift scripts/make-icon.swift
import AppKit

let svg = URL(fileURLWithPath: "docs/superpowers/specs/assets/icon.svg")
guard let image = NSImage(contentsOf: svg) else { fatalError("cannot read \(svg.path)") }
let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = points * scale
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        // The macOS icon grid: the tile covers 824 of 1024.
        let tile = Double(side) * 824 / 1024, margin = (Double(side) - tile) / 2
        image.draw(in: NSRect(x: margin, y: margin, width: tile, height: tile))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
    }
}

let iconutil = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                               arguments: ["-c", "icns", set.path, "-o", "app/AppIcon.icns"])
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
