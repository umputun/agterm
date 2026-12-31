import SwiftUI

struct SettingsView: View {
    let done: () -> Void
    @AppStorage(KeepAwake.key) private var keepAwake = false
    @AppStorage(PhoneLook.key) private var look = PhoneLook.system
    @AppStorage(TerminalFontSize.key) private var textSize = Double(TerminalFontSize.standard)
    @AppStorage(KeepHostSize.key) private var keepHostSize = false
    @AppStorage(SmoothScroll.key) private var smoothScroll = true
    @AppStorage(HideSplitSwitch.key) private var hideSplitSwitch = false
    @AppStorage(ComposeSends.key) private var composeSends = true
    @AppStorage(FlaggedNeedsYou.key) private var flaggedNeedsYou = false
    @AppStorage(ShowSidebarPanels.key) private var sidebarPanels = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Appearance", selection: $look) {
                        Text("System").tag(PhoneLook.system)
                        Text("Light").tag(PhoneLook.light)
                        Text("Dark").tag(PhoneLook.dark)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings-appearance")
                } header: {
                    Text("Appearance")
                } footer: {
                    Text("A pane from a Mac that shares its theme keeps that theme's look.")
                }
                Section {
                    Toggle("Keep screen awake", isOn: $keepAwake)
                        .accessibilityIdentifier("settings-keep-awake")
                } footer: {
                    Text("The screen stays on while agterm is the app in front. The side button still locks the phone.")
                }
                Section {
                    Toggle("Only flagged in NEEDS YOU", isOn: $flaggedNeedsYou)
                        .accessibilityIdentifier("settings-flagged-needs-you")
                    Toggle("Sidebar panels", isOn: $sidebarPanels)
                        .accessibilityIdentifier("settings-sidebar-panels")
                } header: {
                    Text("Session list")
                } footer: {
                    Text("With Only flagged in NEEDS YOU, the list filtered to flagged sessions leaves the others out of NEEDS YOU, "
                         + "and the filter's line counts them. "
                         + "With Sidebar panels, the panels docked in a Mac's sidebar show below the session list on this iPhone.")
                }
                Section {
                    Stepper(value: $textSize, in: Double(TerminalFontSize.range.lowerBound)...Double(TerminalFontSize.range.upperBound)) {
                        LabeledContent("Text size", value: "\(Int(textSize)) pt")
                    }
                    .accessibilityIdentifier("settings-text-size")
                    Button("Reset to \(Int(TerminalFontSize.standard)) pt") { textSize = Double(TerminalFontSize.standard) }
                        .disabled(textSize == Double(TerminalFontSize.standard))
                    Toggle("Keep current size", isOn: $keepHostSize)
                        .accessibilityIdentifier("settings-keep-host-size")
                    Toggle("Smooth scrolling", isOn: $smoothScroll)
                        .accessibilityIdentifier("settings-smooth-scroll")
                    Toggle("Hide split switch", isOn: $hideSplitSwitch)
                        .accessibilityIdentifier("settings-hide-split-switch")
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("Pinch in a session changes the text size too. With Keep current size, a pane you open keeps the size "
                         + "it has on the host instead of fitting the phone: pinch zooms, a sideways drag or two fingers move around it. "
                         + "Without Smooth scrolling, history scrolls a whole line at a time. "
                         + "With Hide split switch, a split's Left / Right row leaves its space to the terminal: swipe sideways to switch.")
                }
                Section {
                    Toggle("Send presses Return", isOn: $composeSends)
                        .accessibilityIdentifier("settings-compose-sends")
                } header: {
                    Text("Compose")
                } footer: {
                    Text("Turned off, compose's Send becomes Insert: the text goes in at the cursor and waits for you to press Return.")
                }
                Section("About") {
                    LabeledContent("Version", value: AppVersion.text)
                        .textSelection(.enabled)
                    Link("Phone guide", destination: URL(string: "https://agterm.com/docs#phone")!)
                    Link("Discussions", destination: URL(string: "https://github.com/umputun/agterm/discussions")!)
                    Link("Support", destination: URL(string: "https://agterm.com/support")!)
                    Link("Privacy policy", destination: URL(string: "https://agterm.com/privacy")!)
                    NavigationLink("Licenses") { LicensesView() }
                        .accessibilityIdentifier("settings-licenses")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }
            }
        }
        // a sheet is its own presentation, so the host list's scheme reaches it only when it opens; a nil scheme set
        // from inside one leaves the earlier pick in place, so System passes the iPhone's own setting
        .preferredColorScheme(look.scheme ?? (SystemAppearance.shared.dark ? .dark : .light))
    }
}

struct LicensesView: View {
    @State private var paragraphs: [String] = []

    var body: some View {
        ScrollView {
            // one Text of the whole file is taller than iOS draws at the largest text sizes and shows blank
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(paragraphs.indices, id: \.self) { Text(paragraphs[$0]) }
            }
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .padding()
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let url = Bundle.main.url(forResource: "Licenses", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return }
            paragraphs = text.components(separatedBy: "\n\n")
        }
    }
}

/// KeepAwake is applied at the app root, since it must hold on every screen, not only while the sheet is open.
enum KeepAwake {
    static let key = "keepScreenAwake"
}

enum KeepHostSize {
    static let key = "keepHostSize"
}

enum HideSplitSwitch {
    static let key = "hideSplitSwitch"
}

enum FlaggedNeedsYou {
    static let key = "flaggedNeedsYou"
}

enum ShowSidebarPanels {
    static let key = "showSidebarPanels"
}

enum SmoothScroll {
    static let key = "smoothScroll"

    static func on(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

/// AppVersion reads the bundle's version; a build not given `MARKETING_VERSION` has none.
enum AppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return "development build" }
        guard let build = info?["CFBundleVersion"] as? String, build != version else { return version }
        return "\(version) (\(build))"
    }
}
