import SwiftUI

struct SettingsView: View {
    let done: () -> Void
    @AppStorage(KeepAwake.key) private var keepAwake = false
    @AppStorage(TerminalFontSize.key) private var textSize = Double(TerminalFontSize.standard)

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Keep screen awake", isOn: $keepAwake)
                        .accessibilityIdentifier("settings-keep-awake")
                } footer: {
                    Text("The screen stays on while agterm is the app in front. The side button still locks the phone.")
                }
                Section {
                    Stepper(value: $textSize, in: Double(TerminalFontSize.range.lowerBound)...Double(TerminalFontSize.range.upperBound)) {
                        LabeledContent("Text size", value: "\(Int(textSize)) pt")
                    }
                    .accessibilityIdentifier("settings-text-size")
                    Button("Reset to \(Int(TerminalFontSize.standard)) pt") { textSize = Double(TerminalFontSize.standard) }
                        .disabled(textSize == Double(TerminalFontSize.standard))
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("Pinch in a session changes it too.")
                }
                Section("About") {
                    LabeledContent("Version", value: AppVersion.text)
                        .textSelection(.enabled)
                    Link("Phone guide", destination: URL(string: "https://agterm.com/docs#phone")!)
                    Link("Discussions", destination: URL(string: "https://github.com/umputun/agterm/discussions")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }
            }
        }
    }
}

/// KeepAwake is applied at the app root, since it must hold on every screen, not only while the sheet is open.
enum KeepAwake {
    static let key = "keepScreenAwake"
}

/// AppVersion reads the bundle's version; a build without `MARKETING_VERSION`, as Debug builds are, has none.
enum AppVersion {
    static var text: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return "development build" }
        guard let build = info?["CFBundleVersion"] as? String, build != version else { return version }
        return "\(version) (\(build))"
    }
}
