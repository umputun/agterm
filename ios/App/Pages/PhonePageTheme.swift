import agtermCore
import Observation
import SwiftUI
import UIKit

enum PhoneLook: String, CaseIterable {
    case system, light, dark

    static let key = "appearance"

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    static var stored: PhoneLook { UserDefaults.standard.string(forKey: key).flatMap(PhoneLook.init) ?? .system }
}

/// SystemAppearance is whether the phone's own look is dark: the Appearance choice, or with System the iPhone's setting.
/// That setting comes from the screen, since a pane drawn in the host's look sets the scene's scheme to match it.
@MainActor
@Observable
final class SystemAppearance {
    static let shared = SystemAppearance()
    private(set) var dark = true

    /// refresh reads the choice and the setting. The screen reports no changes, so this runs each time the app comes to
    /// the front, which includes closing Control Center, and whenever the choice changes.
    func refresh() {
        let now: Bool
        switch PhoneLook.stored {
        case .light: now = false
        case .dark: now = true
        case .system:
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            now = scene.screen.traitCollection.userInterfaceStyle != .light
        }
        if now != dark { dark = now }
    }
}

extension HtmlOverlayTheme {
    /// phone is the theme of a page drawn in iOS's own colors, light or dark as `system` says.
    /// A page opened with its own `background` takes the look that stays readable on it. The sidebar's color is that of
    /// the phone's session list.
    @MainActor static func phone(background: String?, dark system: Bool) -> HtmlOverlayTheme {
        let chosen = background.flatMap { UIColor(agtermHex: $0) }
        let dark = chosen.map(\.isDark) ?? system
        // the high-contrast variants, since the standard yellow and green cannot be read as text on white
        let traits = UITraitCollection {
            $0.userInterfaceStyle = dark ? .dark : .light
            $0.accessibilityContrast = .high
        }
        let list = UITraitCollection {
            $0.userInterfaceStyle = system ? .dark : .light
            $0.accessibilityContrast = UIAccessibility.isDarkerSystemColorsEnabled ? .high : .normal
        }
        let hex = { (color: UIColor) in color.resolvedColor(with: traits).agtermHex }
        let hues = [UIColor.systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPurple, .systemCyan].map(hex)
        let gray = hex(.systemGray)
        return HtmlOverlayTheme(background: (chosen ?? .systemBackground.resolvedColor(with: traits)).agtermHex, foreground: hex(.label),
                                sidebarBackground: UIColor.systemGroupedBackground.resolvedColor(with: list).agtermHex,
                                dark: dark, palette: ["#000000"] + hues + [gray, gray] + hues + ["#ffffff"])
    }
}

/// SystemAppearanceSync catches foreground changes to the iPhone's appearance in System mode.
struct SystemAppearanceSync: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.onChange(of: scheme) { SystemAppearance.shared.refresh() }
    }
}

extension PresentationAppearance {
    /// phone is a terminal look from iOS's own colors, light or dark, the same ones a page in them takes; cursor color
    /// and shape are left to libghostty-vt.
    @MainActor static func phone(dark: Bool) -> PresentationAppearance {
        let theme = HtmlOverlayTheme.phone(background: nil, dark: dark)
        return PresentationAppearance(foreground: theme.foreground, background: theme.background,
                                      sidebarBackground: theme.sidebarBackground, cursor: nil, palette: theme.palette,
                                      cursorStyle: nil, cursorBlink: nil)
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
