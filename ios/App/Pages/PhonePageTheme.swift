import agtermCore
import Observation
import SwiftUI
import UIKit

/// SystemAppearance is the iPhone's own light or dark setting. It comes from the screen, since a pane drawn in the host's
/// look sets the scene's scheme to match it.
@MainActor
@Observable
final class SystemAppearance {
    static let shared = SystemAppearance()
    private(set) var dark = true

    /// refresh reads the setting. The screen reports no changes, so this runs each time the app comes to the front, which
    /// includes closing Control Center.
    func refresh() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let now = scene.screen.traitCollection.userInterfaceStyle != .light
        if now != dark { dark = now }
    }
}

extension HtmlOverlayTheme {
    /// phone is the theme of a page shown apart from any terminal: iOS's own colors, light or dark as `system` says.
    /// A page opened with its own `background` takes the look that stays readable on it.
    @MainActor static func phone(background: String?, dark system: Bool) -> HtmlOverlayTheme {
        let chosen = background.flatMap { UIColor(agtermHex: $0) }
        let dark = chosen.map(\.isDark) ?? system
        // the high-contrast variants, since the standard yellow and green cannot be read as text on white
        let traits = UITraitCollection {
            $0.userInterfaceStyle = dark ? .dark : .light
            $0.accessibilityContrast = .high
        }
        let hex = { (color: UIColor) in color.resolvedColor(with: traits).agtermHex }
        let hues = [UIColor.systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPurple, .systemCyan].map(hex)
        let gray = hex(.systemGray)
        return HtmlOverlayTheme(background: (chosen ?? .systemBackground.resolvedColor(with: traits)).agtermHex, foreground: hex(.label),
                                dark: dark, palette: ["#000000"] + hues + [gray, gray] + hues + ["#ffffff"])
    }
}

/// SystemAppearanceSync reads the iPhone's setting again whenever the scheme the app is drawn in changes, which covers a
/// flip while the app is in front; a pane showing the host's look changes it too, and the read still comes from the screen.
struct SystemAppearanceSync: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.onChange(of: scheme) { SystemAppearance.shared.refresh() }
    }
}

extension PresentationAppearance {
    /// phone is a terminal look from iOS's own colors, light or dark, the same ones a page drawn apart from a terminal
    /// takes; the cursor is left to libghostty-vt.
    @MainActor static func phone(dark: Bool) -> PresentationAppearance {
        let theme = HtmlOverlayTheme.phone(background: nil, dark: dark)
        return PresentationAppearance(foreground: theme.foreground, background: theme.background, cursor: nil,
                                      palette: theme.palette, cursorStyle: nil, cursorBlink: nil)
    }
}

extension UIColor {
    private var components: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        getRed(&red, green: &green, blue: &blue, alpha: nil)
        return (red, green, blue)
    }

    var isDark: Bool { ThemeBrightness.isDark(red: Double(components.red), green: Double(components.green), blue: Double(components.blue)) }

    var agtermHex: String {
        let byte = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(components.red), byte(components.green), byte(components.blue))
    }
}
