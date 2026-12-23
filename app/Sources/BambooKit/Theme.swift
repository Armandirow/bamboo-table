import Foundation

public struct RGB: Equatable, Sendable {
    public let r, g, b: Double

    public static let black = RGB(r: 0, g: 0, b: 0)
    public static let white = RGB(r: 1, g: 1, b: 1)

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// Accepts `#RRGGBB` or `RRGGBB`.
    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? hex.dropFirst() : Substring(hex)
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit), let value = Int(digits, radix: 16) else { return nil }
        self.init(r: Double(value >> 16 & 0xFF) / 255, g: Double(value >> 8 & 0xFF) / 255, b: Double(value & 0xFF) / 255)
    }

    /// WCAG relative luminance.
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public func contrast(with other: RGB) -> Double {
        let (a, b) = (relativeLuminance, other.relativeLuminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Black or white, whichever contrasts more.
    public var readableText: RGB {
        contrast(with: .black) >= contrast(with: .white) ? .black : .white
    }

    /// This colour painted over `base` at the given opacity.
    public func over(_ base: RGB, opacity: Double) -> RGB {
        RGB(r: base.r + (r - base.r) * opacity, g: base.g + (g - base.g) * opacity, b: base.b + (b - base.b) * opacity)
    }

    /// What is behind the selected tab's title: the window, card and row tints of this colour.
    public func selectedRow(on window: RGB) -> RGB {
        over(over(over(window, opacity: Tint.window), opacity: Tint.activeCard), opacity: Tint.selectedRow)
    }

    /// This colour, shifted towards black or white only as far as needed to read on `background`.
    public func legible(on background: RGB) -> RGB {
        let target = background.readableText
        for step in 0...20 {
            let t = Double(step) / 20
            let mixed = RGB(r: r + (target.r - r) * t, g: g + (target.g - g) * t, b: b + (target.b - b) * t)
            if mixed.contrast(with: background) >= 4.5 { return mixed }
        }
        return target
    }
}

/// Opacities of a group colour, shared by the views and the contrast checks.
public enum Tint {
    public static let window = 0.07
    public static let activeCard = 0.14
    public static let selectedRow = 0.38
}

public enum Palette {
    public static let shoot = "#B6F23C"
    public static let groupColors = [shoot, "#6FB35A", "#E5534B", "#E0A63A", "#5AA9E6", "#B48AE8", "#E87FB0"]
}

/// Every colour of the window, for one appearance and one group colour.
public struct Theme: Equatable, Sendable {
    public let dark: Bool
    public let background, sidebar, field, line, text, dim: RGB
    /// Text fields in sheets, which have to stand out from the sheet.
    public let input, inputBorder: RGB
    public let accent, onAccent: RGB

    public init(dark: Bool, accentHex: String?) {
        func rgb(_ hex: String) -> RGB { RGB(hex: hex) ?? RGB(r: 0.5, g: 0.5, b: 0.5) }
        self.dark = dark
        background = rgb(dark ? "#101114" : "#FBFAF6")
        sidebar = rgb(dark ? "#16181C" : "#F2F0E9")
        field = rgb(dark ? "#1C1F24" : "#EFEDE5")
        line = rgb(dark ? "#262A31" : "#E3E0D6")
        text = rgb(dark ? "#ECEEE9" : "#1B1C19")
        dim = rgb(dark ? "#83877F" : "#85847C")
        input = rgb(dark ? "#0C0D10" : "#FFFFFF")
        inputBorder = rgb(dark ? "#4A515C" : "#B9B4A4")
        var base = rgb(accentHex ?? Palette.shoot)
        // Shoot green is too bright for paper.
        if !dark, base == rgb(Palette.shoot) { base = rgb("#3F7D22") }
        // The surface on which a colour is hardest to read.
        accent = base.legible(on: dark ? field : sidebar)
        onAccent = accent.readableText
    }
}
