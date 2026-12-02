import NIOSSH
import SwiftUI

/// HostKeyMismatchView stops a host that presented another key than the one pinned at pairing. There is no way to
/// connect anyway: the host is removed and paired again.
struct HostKeyMismatchView: View {
    let host: Host
    let link: HostLink?
    let remove: () -> Void

    var body: some View {
        List {
            Section {
                Label("The host's identity changed", systemImage: "exclamationmark.shield.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                Text("The connection is refused. If \(host.name) was reinstalled or its host keys were replaced, "
                     + "remove it and pair it again with a new code from the host.")
            }
            Section("Paired") {
                Text(paired).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            }
            Section("Presented now") {
                Text(presented).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    .accessibilityIdentifier("mismatch-presented")
            }
            Section {
                Button("Remove host", role: .destructive, action: remove)
                    .accessibilityIdentifier("mismatch-remove")
            }
        }
        .navigationTitle(host.name)
    }

    private var paired: String {
        (try? NIOSSHPublicKey(openSSHPublicKey: host.hostKey)).map(HostKeyFingerprint.sha256) ?? host.hostKey
    }

    private var presented: String {
        if case .stopped(.hostKeyChanged(let presented)) = link?.state { return presented }
        return "unknown"
    }
}
