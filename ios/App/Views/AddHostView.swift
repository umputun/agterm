import agtermCore
import SwiftUI
import VisionKit

/// AddHostView pairs a host in two steps: this iPhone's key to install on the host, then the host's pairing code.
struct AddHostView: View {
    let model: HostsModel
    let done: () -> Void

    var body: some View {
        NavigationStack {
            KeyStepView(model: model, done: done)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
                }
        }
    }
}

/// KeyStepView is step 1: the key to install and how to install it.
struct KeyStepView: View {
    let model: HostsModel
    let done: () -> Void
    @State private var key: Result<DeviceKey, Error>?
    @State private var copied = false

    var body: some View {
        List {
            Section("This iPhone's key") {
                switch key {
                case .success(let key):
                    LabeledContent("Name", value: DeviceKey.comment)
                    Text(DeviceKey.needsPresence ? "Secure Enclave · Face ID to use" : "Software key · simulator only")
                        .foregroundStyle(.secondary)
                    Text(key.line)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("add-key")
                    Button(copied ? "Copied" : "Copy public key", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = key.line
                        copied = true
                    }
                    ShareLink("Share…", item: key.line)
                case .failure(let error):
                    Text("This iPhone's key could not be created: \(error.localizedDescription)").foregroundStyle(.red)
                case nil:
                    ProgressView()
                }
            }
            Section("On the host") {
                Label("On a Mac: open agterm's Settings ▸ Phones ▸ Add Phone…, paste the key and press Install. On the next step, scan the code it shows.",
                      systemImage: "desktopcomputer")
                Label("On a server: run `agtermctl phone add --json`, paste the key and press Return. On the next step, enter the server's address and one of its key fingerprints from that output.",
                      systemImage: "server.rack")
            }
            Section {
                NavigationLink("Next: pair with the host") { ScanStepView(model: model, done: done) }
                    .disabled(!hasKey)
                    .accessibilityIdentifier("add-next")
            }
        }
        .navigationTitle("Add a host")
        .task { key = Result { try model.deviceKey() } }
    }

    private var hasKey: Bool {
        if case .success = key { return true }
        return false
    }
}

/// ScanStepView is step 2: the host's pairing code, scanned or typed, then the first connection.
struct ScanStepView: View {
    let model: HostsModel
    let done: () -> Void
    @State private var pairing: Pairing?
    @State private var manual = false
    @State private var problem: String?

    var body: some View {
        Group {
            if let pairing {
                PairingProgressView(pairing: pairing, done: done) { self.pairing = nil }
            } else {
                List {
                    if Self.canScan {
                        Section {
                            CodeScanner { take($0) }
                                .frame(height: 300)
                                .listRowInsets(EdgeInsets())
                        } footer: {
                            Text("Scan the pairing code a Mac shows after installing the key.")
                        }
                    } else {
                        Section {
                            Text("The camera is not available, so enter the host's address and fingerprint by hand.")
                        }
                    }
                    if let problem {
                        Section { Text(problem).foregroundStyle(.red).accessibilityIdentifier("add-problem") }
                    }
                    Section {
                        Button("Enter address and fingerprint by hand") { manual = true }
                            .accessibilityIdentifier("add-manual")
                    }
                }
            }
        }
        .navigationTitle("Pair with the host")
        .sheet(isPresented: $manual) {
            ManualCodeView { code in
                manual = false
                begin(code)
            }
        }
        .onDisappear { pairing?.cancel() }
    }

    static var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    private func take(_ text: String) {
        guard pairing == nil else { return }
        guard let code = PairingCode(url: text) else {
            problem = "That is not an agterm pairing code."
            return
        }
        begin(code)
    }

    private func begin(_ code: PairingCode) {
        do {
            let pairing = try model.pairing(code)
            pairing.start()
            self.pairing = pairing
            problem = nil
        } catch {
            problem = "This iPhone's key is not available: \(error.localizedDescription)"
        }
    }
}

/// ManualCodeView takes a pairing code's fields by hand, checked as a scanned code is.
struct ManualCodeView: View {
    let submit: (PairingCode) -> Void
    @State private var address = ""
    @State private var port = "22"
    @State private var user = ""
    @State private var fingerprint = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Address", text: $address).accessibilityIdentifier("manual-address")
                TextField("Port", text: $port).keyboardType(.numberPad).accessibilityIdentifier("manual-port")
                TextField("User", text: $user).accessibilityIdentifier("manual-user")
                TextField("SHA256:…", text: $fingerprint, axis: .vertical).accessibilityIdentifier("manual-fingerprint")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("Host by hand")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") { code.map(submit) }.disabled(code == nil).accessibilityIdentifier("manual-connect")
                }
            }
        }
    }

    /// code is the typed fields as a pairing code, nil until they would pass as a scanned one.
    var code: PairingCode? {
        Self.code(address: address, port: port, user: user, fingerprint: fingerprint)
    }

    static func code(address: String, port: String, user: String, fingerprint: String) -> PairingCode? {
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let port = Int(trimmed(port)) else { return nil }
        let typed = PairingCode(host: trimmed(address), port: port, user: trimmed(user), fingerprints: [trimmed(fingerprint)])
        return PairingCode(url: typed.url)
    }
}

/// PairingProgressView follows the first connection to a host being paired.
struct PairingProgressView: View {
    let pairing: Pairing
    let done: () -> Void
    let back: () -> Void

    var body: some View {
        List {
            Section {
                switch pairing.state {
                case .connecting:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Connecting to \(Host.name(for: pairing.code))…")
                    }
                case .keyRefused:
                    Text("\(Host.name(for: pairing.code)) refused this iPhone's key. Install the key on the host, then Retry.")
                    retry
                case .presenceNeeded:
                    Text("Face ID or the passcode is needed to use this iPhone's key.")
                    retry
                case .hostKeyNotInCode(let presented):
                    Text("The host presented a key its pairing code does not list (\(presented)). "
                         + "The connection is refused; scan the code again from the host itself.")
                        .foregroundStyle(.red)
                    Button("Back", action: back)
                case .unreachable(let reason):
                    Text("Could not reach \(pairing.code.host): \(reason)")
                    retry
                case .duplicate(let name):
                    Text("\(name) is already added. Remove it first to pair it again.")
                    Button("Back", action: back)
                case .paired(let host):
                    Text("\(host.name) is paired.")
                    Button("Done", action: done).accessibilityIdentifier("pairing-done")
                }
            }
            .accessibilityIdentifier("pairing-state")
        }
    }

    private var retry: some View {
        Button("Retry") { pairing.start() }.accessibilityIdentifier("pairing-retry")
    }
}

/// CodeScanner reads QR codes with VisionKit and hands each payload over.
struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                if let payload = code.payloadStringValue { found(payload) }
            }
        }
    }
}
