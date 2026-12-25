import AppKit
import agtermCore

extension NSColor {
    /// tint maps a sidebar tint to a color that follows light and dark: the system one of the same name, or
    /// `TintColor.pinkHex` for pink.
    static func tint(_ color: TintColor) -> NSColor {
        switch color {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        case .teal: .systemTeal
        case .pink: tintPink
        case .brown: .systemBrown
        case .indigo: .systemIndigo
        case .mint: .systemMint
        }
    }

    private static let tintPink = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(agtermHex: isDark ? TintColor.pinkHex.dark : TintColor.pinkHex.light) ?? .systemPink
    }

    /// tint resolves a name as above and a hex to its fixed sRGB color.
    static func tint(_ value: TintValue) -> NSColor {
        switch value {
        case let .named(color): tint(color)
        case let .hex(hex): NSColor(agtermHex: hex) ?? .labelColor
        }
    }
}
