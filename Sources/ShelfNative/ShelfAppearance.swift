import AppKit
import ShelfCore
import SwiftUI

extension ShelfTheme {
    init(effectiveAppearance: NSAppearance?) {
        self = effectiveAppearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
    var windowAppearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }

    var windowColor: NSColor { neutral(light: 0.98, dark: 0.10) }
    var canvas: Color { Color(nsColor: windowColor) }
    var surface: Color { Color(nsColor: neutral(light: 1.0, dark: 0.15)) }
    var inset: Color { Color(nsColor: neutral(light: 0.95, dark: 0.12)) }
    var divider: Color { Color(nsColor: neutral(light: 0.86, dark: 0.27)) }

    private func neutral(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(srgbRed: self == .dark ? dark : light,
                green: self == .dark ? dark : light,
                blue: self == .dark ? dark : light, alpha: 1)
    }
}
