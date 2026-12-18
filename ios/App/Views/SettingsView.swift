import SwiftUI

struct SettingsView: View {
    let done: () -> Void
    @AppStorage(KeepAwake.key) private var keepAwake = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Keep screen awake", isOn: $keepAwake)
                        .accessibilityIdentifier("settings-keep-awake")
                } footer: {
                    Text("The screen stays on while agterm is the app in front. The side button still locks the phone.")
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
