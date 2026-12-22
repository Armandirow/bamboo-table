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
