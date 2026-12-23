import AppKit
import BambooKit
import Testing
@testable import BambooTable

/// The colours of the opaque pixels of an image.
private func painted(_ image: NSImage) throws -> [NSColor] {
    let side = 128
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    return (0..<side).flatMap { x in
        (0..<side).compactMap { y in bitmap.colorAt(x: x, y: y).flatMap { $0.alphaComponent > 0.99 ? $0 : nil } }
    }
}

private func close(_ color: NSColor, _ rgb: RGB) -> Bool {
    abs(color.redComponent - rgb.r) < 0.03 && abs(color.greenComponent - rgb.g) < 0.03 && abs(color.blueComponent - rgb.b) < 0.03
}

@MainActor @Test(arguments: [true, false])
func markIsTheIconWithItsDiscs(dark: Bool) throws {
    let pixels = try painted(Artwork.mark(dark: dark))
    let disc = try #require(RGB(hex: dark ? "#B6F23C" : "#C8362A"))
    #expect(pixels.contains { close($0, disc) })
}

@MainActor @Test func groveTakesTheGivenColour() throws {
    let red = RGB(r: 1, g: 0, b: 0)
    let pixels = try painted(Artwork.grove(red))
    #expect(pixels.count > 100)
    #expect(pixels.allSatisfy { close($0, red) })
}

@MainActor @Test func shootIsFilledAndCut() throws {
    let red = RGB(r: 1, g: 0, b: 0), blue = RGB(r: 0, g: 0, b: 1)
    let pixels = try painted(Artwork.shoot(fill: red, cut: blue))
    #expect(pixels.filter { close($0, red) }.count > 500)
    #expect(pixels.contains { close($0, blue) })
}

/// Views redraw on every keystroke; the drawings must not be parsed each time.
@MainActor @Test func drawingsAreParsedOnce() {
    let green = RGB(r: 0, g: 1, b: 0)
    #expect(Artwork.grove(green) === Artwork.grove(green))
    #expect(Artwork.grove(green) !== Artwork.grove(RGB(r: 1, g: 0, b: 0)))
}
