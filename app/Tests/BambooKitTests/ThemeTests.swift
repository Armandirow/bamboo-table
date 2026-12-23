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

private func rgb(_ hex: String) -> RGB { RGB(hex: hex)! }

@Test func surfacesAreTheDesignColours() {
    let dark = Theme(dark: true, accentHex: nil)
    #expect([dark.background, dark.sidebar, dark.field, dark.text, dark.dim, dark.input, dark.inputBorder]
        == ["#101114", "#16181C", "#1C1F24", "#ECEEE9", "#83877F", "#0C0D10", "#4A515C"].map(rgb))
    let light = Theme(dark: false, accentHex: nil)
    #expect([light.background, light.sidebar, light.field, light.text, light.dim, light.input, light.inputBorder]
        == ["#FBFAF6", "#F2F0E9", "#EFEDE5", "#1B1C19", "#85847C", "#FFFFFF", "#B9B4A4"].map(rgb))
}

@Test(arguments: Palette.groupColors + ["#FFFFFF", "#000000", "#FFFF00"], [true, false])
func accentReadsOnEverySurface(hex: String, dark: Bool) {
    let theme = Theme(dark: dark, accentHex: hex)
    for surface in [theme.background, theme.sidebar, theme.field] {
        #expect(theme.accent.contrast(with: surface) >= 4.5)
    }
    #expect(theme.onAccent.contrast(with: theme.accent) >= 4.5)
}

@Test func shootGreenIsTheDefaultGroupColour() {
    #expect(Palette.shoot == "#B6F23C")
    #expect(Palette.groupColors.first == Palette.shoot)
    #expect(Theme(dark: true, accentHex: nil).accent == rgb("#B6F23C"))
    #expect(Theme(dark: true, accentHex: Palette.shoot).accent == rgb("#B6F23C"))
    let light = Theme(dark: false, accentHex: Palette.shoot)
    #expect(light.accent == rgb("#3F7D22").legible(on: light.sidebar))
}

@Test func unreadableColourStringGivesGrey() {
    let accent = Theme(dark: true, accentHex: "nonsense").accent
    #expect(accent.r == accent.g && accent.g == accent.b)
}
