import BambooKit
import SwiftUI

extension Color {
    init(_ rgb: RGB) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b) }
}

extension RGB {
    static func of(_ group: ConnectionGroup) -> RGB { RGB(hex: group.colorHex) ?? RGB(r: 0.5, g: 0.5, b: 0.5) }

    /// Roughly the window background, for legibility checks.
    static func window(_ scheme: ColorScheme) -> RGB {
        scheme == .dark ? RGB(r: 0.12, g: 0.12, b: 0.12) : RGB(r: 0.96, g: 0.96, b: 0.96)
    }
}

extension Color {
    /// The same colour at a lower opacity.
    init(_ rgb: RGB, _ opacity: Double) { self.init(red: rgb.r, green: rgb.g, blue: rgb.b, opacity: opacity) }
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

extension View {
    /// Colours this view and its children after the appearance and the group.
    func themed(_ group: ConnectionGroup?) -> some View { modifier(Themed(group: group)) }
}
