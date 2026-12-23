import AppKit
import BambooKit
import SwiftUI

extension RGB {
    static func of(_ group: ConnectionGroup) -> RGB { RGB(hex: group.colorHex) ?? RGB(r: 0.5, g: 0.5, b: 0.5) }
}

extension Color {
    init(_ rgb: RGB) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
    /// The same colour at a lower opacity.
    init(_ rgb: RGB, _ opacity: Double) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b, opacity: opacity) }
}

extension NSColor {
    convenience init(_ rgb: RGB, _ opacity: Double = 1) {
        self.init(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: opacity)
    }
}

extension EnvironmentValues {
    @Entry var theme = Theme(dark: true, accentHex: nil)
}

private struct Themed: ViewModifier {
    let group: ConnectionGroup?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let theme = Theme(dark: scheme == .dark, accentHex: group?.colorHex)
        content
            .environment(\.theme, theme)
            .tint(Color(theme.accent))
            .foregroundStyle(Color(theme.text), Color(theme.dim))
    }
}

private struct SheetSurface: ViewModifier {
    let group: ConnectionGroup?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(Color(Theme(dark: scheme == .dark, accentHex: group?.colorHex).background))
            .themed(group)
    }
}

extension View {
    /// A sheet in the colours of a group.
    func themedSheet(_ group: ConnectionGroup?) -> some View { modifier(SheetSurface(group: group)) }

    /// Colours this view and its children after the appearance and the group.
    func themed(_ group: ConnectionGroup?) -> some View { modifier(Themed(group: group)) }
}
