import agtermCore
import SwiftUI

/// Appearance tab: Terminal (font family, size, cursor, theme) and Window (toolbar mode, background opacity + blur,
/// sidebar tint + font size, pane/backdrop mute), each persisting and live-applying via `SettingsModel`.
struct AppearanceSettingsView: View {
    let model: SettingsModel
    private let themes = SettingsCatalog.themeNames()
    private let fonts = SettingsCatalog.monospacedFontFamilies()
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Form {
            Section("Terminal") {
                HStack(spacing: 16) {
                    Picker(selection: fontFamily) {
                        Text("Default").tag(String?.none)
                        ForEach(fonts, id: \.self) { Text($0).tag(String?.some($0)) }
                    } label: {
                        Text("Font name").help("The terminal font. Default leaves it to your Ghostty config")
                    }
                    .accessibilityIdentifier("settings-font-family")
                    .frame(maxWidth: .infinity)

                    Divider()

                    Stepper(value: fontSize, in: 8 ... 32, step: 1) {
                        Text("Font size: \(Int(model.settings.fontSize ?? 13))")
                            .help("The terminal font size in points")
                    }
                    .accessibilityIdentifier("settings-font-size")
                    .frame(maxWidth: .infinity)
                }

                HStack(spacing: 16) {
                    // "Default" is a state, not a synonym for Block: it emits no `cursor-style`, so the
                    // config chain still picks the shape, where Block writes an override that beats it.
                    Picker(selection: cursorStyle) {
                        Text("Default").tag(AppSettings.CursorStyle?.none)
                        Text("Block").tag(AppSettings.CursorStyle?.some(.block))
                        Text("Bar").tag(AppSettings.CursorStyle?.some(.bar))
                        Text("Underline").tag(AppSettings.CursorStyle?.some(.underline))
                    } label: {
                        Text("Cursor shape").help("The terminal cursor's shape. Default leaves it to your Ghostty config")
                    }
                    .accessibilityIdentifier("settings-cursor-style")
                    .frame(maxWidth: .infinity)

                    Divider()

                    // three rows, not a toggle: Default emits nothing, which is the only state that leaves
                    // DEC mode 12 able to drive the blink.
                    Picker(selection: cursorBlink) {
                        Text("Default").tag(Bool?.none)
                        Text("Blink").tag(Bool?.some(true))
                        Text("Steady").tag(Bool?.some(false))
                    } label: {
                        Text("Cursor blink").help("Default keeps your Ghostty config's blink and lets a program change it. A program's cursor style can still override Blink or Steady")
                    }
                    .accessibilityIdentifier("settings-cursor-blink")
                    .frame(maxWidth: .infinity)
                }

                // the CURRENT appearance's theme; while following, the on-screen side. The "default ghostty"
                // row shows only when NOT following — a dual conditional needs two named themes.
                HStack(spacing: 16) {
                    Picker(selection: themeForCurrentAppearance) {
                        if !following { Text("default ghostty").tag(String?.none) }
                        ForEach(themes, id: \.self) { Text($0).tag(String?.some($0)) }
                    } label: {
                        Text("Theme").help("The terminal color theme. While following the system, the one for the appearance you are in")
                    }
                    .accessibilityIdentifier("settings-theme")
                    .frame(maxWidth: .infinity)

                    Divider()

                    Toggle(isOn: followSystemAppearance) {
                        Text("Follow system appearance").help("Add a theme for the other macOS appearance, so the theme follows light and dark mode")
                    }
                    .accessibilityIdentifier("settings-follow-appearance")
                    .frame(maxWidth: .infinity)
                }

                // only while following: the OTHER appearance's theme. ghostty resolves the active side at
                // runtime, so a light/dark flip rewrites no config.
                if following {
                    Picker(selection: alternateTheme) {
                        ForEach(themes, id: \.self) { Text($0).tag(String?.some($0)) }
                    } label: {
                        Text(GhosttyApp.currentIsDark() ? "Light theme" : "Dark theme")
                            .help("The theme used while macOS is in the other appearance")
                    }
                    .accessibilityIdentifier("settings-theme-dark")
                    SettingHint("Used when macOS is in \(GhosttyApp.currentIsDark() ? "light" : "dark") mode.")
                }
            }

            Section("Window") {
                Picker(selection: toolbarMode) {
                    Text("Normal").tag(ToolbarMode.normal)
                    Text("Compact").tag(ToolbarMode.compact)
                    Text("Hidden").tag(ToolbarMode.hidden)
                } label: {
                    Text("Toolbar").help("Normal adds the working directory under the title, Compact keeps one row, Hidden removes the title bar")
                }
                .accessibilityIdentifier("settings-toolbar-mode")

                HStack {
                    Text("Background Opacity").help("How opaque the terminal window's background is")
                    Slider(value: backgroundOpacity, in: 0 ... 1,
                           onEditingChanged: { editing in if !editing { model.commitBackgroundSettings() } })
                        .accessibilityIdentifier("settings-bg-opacity")
                    Text("\(Int(((model.settings.backgroundOpacity ?? 1) * 100).rounded()))%")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }

                HStack {
                    Text("Background Blur").help("How much the desktop behind a see-through window is blurred. Needs opacity below 100%")
                    Slider(value: backgroundBlur, in: 0 ... 100,
                           onEditingChanged: { editing in if !editing { model.commitBackgroundSettings() } })
                        .accessibilityIdentifier("settings-bg-blur")
                    Text("\(model.settings.backgroundBlur ?? 0)")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
                .disabled((model.settings.backgroundOpacity ?? 1) >= 1)
                Toggle(isOn: ignoreReduceTransparency) {
                    Text("Ignore Reduce Transparency").help("Keep the window's opacity and blur while macOS Reduce Transparency is on. Palettes stay opaque")
                }
                .accessibilityIdentifier("settings-ignore-reduce-transparency")
                if AppSettings.windowReducesTransparency(system: reduceTransparency,
                                                         ignoring: model.settings.ignoreReduceTransparency == true) {
                    SettingHint("Reduce Transparency is on; saved opacity and blur apply when it is off.")
                } else {
                    SettingHint("Blur needs opacity below 100%.")
                }

                HStack {
                    Text("Sidebar Tint").help("How much lighter or darker the sidebar is than the terminal background")
                    Slider(value: sidebarBackgroundShift, in: 0 ... 10, step: 1)
                        .accessibilityIdentifier("settings-sidebar-shift")
                    Text(sidebarShiftLabel)
                        .monospacedDigit()
                        .frame(width: 64, alignment: .trailing)
                }

                HStack(spacing: 16) {
                    Stepper(value: sidebarFontSize, in: AppSettings.sidebarFontSizeRange, step: 1) {
                        Text("Sidebar font size: \(Int(model.settings.effectiveSidebarFontSize))")
                            .help("Text size of sidebar rows and of the file list beside a page, which also sets their height")
                    }
                    .accessibilityIdentifier("settings-sidebar-font-size")
                    .frame(maxWidth: .infinity)

                    Divider()

                    Picker(selection: sidebarDensity) {
                        ForEach(SidebarDensity.allCases, id: \.self) { density in
                            Text(density.displayName).tag(density)
                        }
                    } label: {
                        Text("Sidebar density").help("Compact gives shorter sidebar rows and a smaller indent")
                    }
                    .accessibilityIdentifier("settings-sidebar-density")
                    .frame(maxWidth: .infinity)
                }

                Picker(selection: sidebarWorkspaceWeight) {
                    ForEach(SidebarWorkspaceWeight.allCases, id: \.self) { weight in
                        Text(weight.displayName).tag(weight)
                    }
                } label: {
                    Text("Workspace name weight").help("Font weight of workspace names; Regular matches session names")
                }
                .accessibilityIdentifier("settings-sidebar-workspace-weight")

                Stepper(value: interfaceFontSize, in: AppSettings.interfaceFontSizeRange, step: 1) {
                    Text("Palette and switcher font size: \(Int(model.settings.effectiveInterfaceFontSize))")
                        .help("Text size in the command palettes, pickers, the Ctrl-Tab switcher and title-bar lists")
                }
                .accessibilityIdentifier("settings-interface-font-size")

                HStack {
                    Text("Inactive pane and backdrop mute")
                        .help("How much the inactive half of a split, and the session behind an overlay or the quick terminal, dims")
                    Slider(value: inactivePaneMuteStrength, in: 0 ... 10, step: 1)
                        .accessibilityIdentifier("settings-inactive-pane-mute")
                    Text("\(model.settings.inactivePaneMuteStrength ?? AppSettings.defaultInactivePaneMuteStrength)")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var fontFamily: Binding<String?> {
        Binding(get: { model.settings.fontFamily }, set: { model.setFontFamily($0) })
    }

    private var fontSize: Binding<Double> {
        Binding(get: { model.settings.fontSize ?? 13 }, set: { model.setFontSize($0) })
    }

    /// nil is the From config row; a shape this version does not offer (a future one, or a hand-written
    /// `block_hollow`) resolves to nil too, so the picker shows From config rather than a blank selection.
    private var cursorStyle: Binding<AppSettings.CursorStyle?> {
        Binding(get: { model.settings.effectiveCursorStyle }, set: { model.setCursorStyle($0) })
    }

    /// Passed through as ghostty's own three states; nil is Program controlled (see `AppSettings.cursorBlink`).
    private var cursorBlink: Binding<Bool?> {
        Binding(get: { model.settings.cursorBlink }, set: { model.setCursorBlink($0) })
    }

    /// The sidebar row-text size.
    private var sidebarFontSize: Binding<Double> {
        Binding(get: { model.settings.effectiveSidebarFontSize },
                set: { model.setSidebarFontSize($0 == AppSettings.defaultSidebarFontSize ? nil : $0) })
    }

    private var sidebarDensity: Binding<SidebarDensity> {
        Binding(get: { model.settings.effectiveSidebarDensity }, set: { model.setSidebarDensity($0) })
    }

    private var sidebarWorkspaceWeight: Binding<SidebarWorkspaceWeight> {
        Binding(get: { model.settings.effectiveSidebarWorkspaceWeight }, set: { model.setSidebarWorkspaceWeight($0) })
    }

    /// The palette, picker and session-switcher text size.
    private var interfaceFontSize: Binding<Double> {
        Binding(get: { model.settings.effectiveInterfaceFontSize },
                set: { model.setInterfaceFontSize($0 == AppSettings.defaultInterfaceFontSize ? nil : $0) })
    }

    /// Whether the terminal follows the macOS appearance — reveals the alternate picker.
    private var following: Bool { model.settings.followSystemAppearance == true }

    /// Picker 1: the CURRENT appearance's theme — the dark slot while following in dark mode, else `theme`.
    private var themeForCurrentAppearance: Binding<String?> {
        Binding(get: { model.settings.activeTheme(isDark: GhosttyApp.currentIsDark()) },
                set: { model.setThemeForCurrentAppearance($0) })
    }

    /// Picker 2, only while following: the OTHER appearance's theme — light slot in dark mode, dark in light.
    private var alternateTheme: Binding<String?> {
        Binding(get: { GhosttyApp.currentIsDark() ? model.settings.theme : model.settings.darkTheme },
                set: { model.setAlternateTheme($0) })
    }

    /// The "Follow system appearance" toggle — `setFollowSystemAppearance` seeds/collapses the two slots.
    private var followSystemAppearance: Binding<Bool> {
        Binding(get: { model.settings.followSystemAppearance == true },
                set: { model.setFollowSystemAppearance($0) })
    }

    /// PREVIEWS live (apply without save) per drag tick and debounces; `onEditingChanged` flushes on release.
    private var backgroundOpacity: Binding<Double> {
        Binding(get: { model.settings.backgroundOpacity ?? 1 },
                set: { model.previewBackgroundOpacity($0 >= 1 ? nil : $0) })
    }

    private var ignoreReduceTransparency: Binding<Bool> {
        Binding(get: { model.settings.ignoreReduceTransparency == true },
                set: { model.setIgnoreReduceTransparency($0 ? true : nil) })
    }

    /// Previews and flushes like `backgroundOpacity`.
    private var backgroundBlur: Binding<Double> {
        Binding(get: { Double(model.settings.backgroundBlur ?? 0) },
                set: { model.previewBackgroundBlur($0 <= 0 ? nil : Int($0.rounded())) })
    }

    /// Neutral is 5.
    private var sidebarBackgroundShift: Binding<Double> {
        Binding(get: { Double(model.settings.sidebarBackgroundShift ?? AppSettings.defaultSidebarBackgroundShift) },
                set: { value in
                    let strength = Int(value.rounded())
                    model.setSidebarBackgroundShift(strength == AppSettings.defaultSidebarBackgroundShift ? nil : strength)
                })
    }

    /// "None" at the neutral center, else the direction and magnitude away from it (e.g. "Lighter 2").
    private var sidebarShiftLabel: String {
        let offset = (model.settings.sidebarBackgroundShift ?? AppSettings.defaultSidebarBackgroundShift)
            - AppSettings.defaultSidebarBackgroundShift
        if offset == 0 { return "None" }
        return offset < 0 ? "Lighter \(-offset)" : "Darker \(offset)"
    }

    /// `.compact` is the default; `.normal`/`.hidden` write an explicit mode.
    private var toolbarMode: Binding<ToolbarMode> {
        Binding(get: { model.settings.effectiveToolbarMode },
                set: { model.setToolbarMode($0 == .compact ? nil : $0) })
    }

    /// nil (the default) reads as `defaultInactivePaneMuteStrength`.
    private var inactivePaneMuteStrength: Binding<Double> {
        Binding(get: { Double(model.settings.inactivePaneMuteStrength ?? AppSettings.defaultInactivePaneMuteStrength) },
                set: { let v = Int($0.rounded()); model.setInactivePaneMuteStrength(v == AppSettings.defaultInactivePaneMuteStrength ? nil : v) })
    }
}
