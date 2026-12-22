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
