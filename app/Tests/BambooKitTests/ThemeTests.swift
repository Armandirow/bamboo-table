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

@Test(arguments: ["#FFFFFF", "#FFFF00", "#000000", "#101080", "#808080", "#6FB35A"],
      [RGB.white, RGB(r: 0.12, g: 0.12, b: 0.12)])
func selectedTabTextIsReadable(hex: String, window: RGB) throws {
    let background = try #require(RGB(hex: hex)).selectedRow(on: window)
    #expect(background.contrast(with: background.readableText) >= 4.5)
}

@Test func selectedRowStacksTheThreeTints() {
    let row = RGB.white.selectedRow(on: .black)
    let expected = 1 - (1 - 0.07) * (1 - 0.14) * (1 - 0.38)
    #expect(abs(row.r - expected) < 0.0001)
}
