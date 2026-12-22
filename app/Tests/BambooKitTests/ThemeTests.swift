import Testing
@testable import BambooKit

@Test func readableTextOnExtremes() {
    #expect(RGB(hex: "#FFFFF0")?.readableText == .black)
    #expect(RGB(hex: "#101020")?.readableText == .white)
}

@Test(arguments: Palette.groupColors + ["#808080"])
func readableTextMeetsContrast(hex: String) throws {
    let color = try #require(RGB(hex: hex))
    #expect(color.contrast(with: color.readableText) >= 4.5)
}

@Test(arguments: ["", "#12", "zzzzzz", "#+12345"])
func badHexReturnsNil(hex: String) {
    #expect(RGB(hex: hex) == nil)
}

@Test(arguments: ["#FFFF00", "#FFFFFF", "#000000", "#101080", "#6FB35A"], [RGB.white, RGB(r: 0.07, g: 0.08, b: 0.07)])
func groupColoredTextStaysLegible(hex: String, background: RGB) throws {
    let color = try #require(RGB(hex: hex))
    let text = color.legible(on: background)
    #expect(text.contrast(with: background) >= 4.5)
    if color.contrast(with: background) >= 4.5 { #expect(text == color) }
}
