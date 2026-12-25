import agtermCore
import SwiftUI
import VisionKit

/// AddHostView pairs a host from one scan of the code the host shows, or that code pasted.
struct AddHostView: View {
    let model: HostsModel
    let rename: (Host, String) -> Void
    let done: () -> Void
    @State private var pairing: Pairing?
    @State private var problem: String?
    // without Apple's user-assigned-device-name entitlement UIDevice.name is only "iPhone"
    @AppStorage("pairingName") private var name = "iPhone"
    @FocusState private var naming: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let pairing {
                    PairingProgressView(pairing: pairing, rename: rename) { self.pairing = nil }
                } else {
                    scanList
                }
            }
            .navigationTitle("Add Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if case .paired = pairing?.state {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: done).accessibilityIdentifier("pairing-done")
                    }
                } else {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: done) }
                }
            }
        }
        .onDisappear { pairing?.cancel() }
    }

    private var scanList: some View {
        List {
            Section {
                TextField("Name", text: $name)
                    .focused($naming)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onChange(of: name) { _, typed in
                        let clean = AuthorizedPhones.cleanName(typed)
                        if clean != typed { name = clean }
                    }
                    .accessibilityIdentifier("add-name")
            } header: {
                Text("This iPhone's name on the host")
            } footer: {
                Text("No spaces or quotes.")
            }
            if Self.canScan {
                Section {
                    // a scan starts pairing at once, so the camera waits until the name is finished
                    if naming {
                        Text("Scanning resumes when the name is done.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 320)
                    } else {
                        CodeScanner { take($0) }
                            .frame(height: 320)
                            .listRowInsets(EdgeInsets())
                    }
                }
            }
            Section {
                Text("Scan the code in agterm on your Mac: **Settings ▸ Phones ▸ Add Phone**. On a server, run `agtermctl phone pair`.")
                    .accessibilityIdentifier("add-instructions")
                if let problem {
                    Text(problem).foregroundStyle(.red).accessibilityIdentifier("add-problem")
                }
                // SwiftUI runs this handler off the main thread; without @Sendable it inherits the view's main-actor
                // isolation and the runtime check aborts the app
                PasteButton(payloadType: String.self) { @Sendable strings in
                    let text = strings.first ?? ""
                    Task { @MainActor in
                        naming = false
                        take(text)
                    }
                }
                .accessibilityIdentifier("add-paste")
            } footer: {
                Text(Self.canScan ? "Paste takes a code copied with Copy Code on the Mac." : "This iPhone cannot scan: use Copy Code on the Mac, then Paste here.")
            }
        }
    }

    static var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    /// ScanProblem is why a scanned or pasted text cannot start a pairing.
    enum ScanProblem: String, Error {
        case notACode = "That is not an agterm pairing code."
        case noInvite = "This code is from an older agterm. Update agterm on the host and show a new code."
    }

    static func code(from text: String) -> Result<PairingCode, ScanProblem> {
        guard let code = PairingCode(url: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .failure(.notACode) }
        return code.inviteSeed == nil ? .failure(.noInvite) : .success(code)
    }

    private func take(_ text: String) {
        guard pairing == nil else { return }
        guard !name.isEmpty else {
            problem = "Type this iPhone's name first."
            return
        }
        let code: PairingCode
        switch Self.code(from: text) {
        case .success(let scanned): code = scanned
        case .failure(let scanProblem):
            problem = scanProblem.rawValue
            return
        }
        do {
            let pairing = try model.pairing(code, name: name)
            pairing.start()
            self.pairing = pairing
            problem = nil
        } catch {
            problem = "This iPhone's key is not available: \(error.localizedDescription)"
        }
    }
}

/// PairingProgressView follows a pairing from the scan to the first connection with this iPhone's own key.
struct PairingProgressView: View {
    let pairing: Pairing
    let rename: (Host, String) -> Void
    let back: () -> Void
    /// hostName is the name typed for the host just paired, nil while untouched.
    @State private var hostName: String?

    var body: some View {
        List {
            switch pairing.state {
            case .paired(let host):
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 48)).foregroundStyle(.green)
                        Text("Paired").font(.title2.bold())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                Section {
                    LabeledContent("Name") {
                        TextField(Host.name(at: host.address), text: Binding(get: { hostName ?? host.name }, set: { hostName = $0 }))
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .accessibilityIdentifier("pairing-host-name")
                    }
                    LabeledContent("Host", value: host.address)
                    LabeledContent("Account", value: host.user)
                }
                .accessibilityIdentifier("pairing-state")
            default:
                Section {
                    status
                }
                .accessibilityIdentifier("pairing-state")
            }
        }
        // a swipe down closes the sheet without Done
        .onDisappear {
            if case .paired(let host) = pairing.state, let hostName { rename(host, hostName) }
        }
    }

    @Environment(\.openURL) private var openURL

    private var name: String { Host.name(at: pairing.code.host) }

    static func message(_ failure: DialFailure, host: String, port: Int) -> String {
        switch failure {
        case .unreachable:
            "Could not reach \(host). Check your network connection. "
                + "If this host is on your local network, allow Local Network access for Agterm in Settings."
        case .refused: "\(host) refused the connection on port \(port). Check that ssh is listening there."
        case .timedOut: "Connecting to \(host) timed out."
        }
    }

    @ViewBuilder
    private var status: some View {
        switch pairing.state {
        case .connecting:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Pairing with **\(name)**")
                }
                Text("Checking the host's identity and installing this iPhone's key…").foregroundStyle(.secondary)
            }
        case .waitingForHost:
            HStack(spacing: 10) {
                ProgressView()
                Text("Waiting for **\(name)**")
            }
        case .confirming(let digits):
            VStack(spacing: 10) {
                Text("Confirm on \(name)").font(.headline)
                Text("\(digits.prefix(3)) \(digits.suffix(3))")
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .accessibilityIdentifier("pairing-digits")
                Text("Check that \(name) shows the same digits and confirm there.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        case .notConfirmed:
            Text("\(name) did not confirm this iPhone. Show a new code on the host and scan it.")
            Button("Scan Again", action: back).accessibilityIdentifier("pairing-back")
        case .codeRefused:
            Text("\(name) no longer takes this code: it was used, it expired, or it was cancelled. Show a new code on the host and scan it.")
            Button("Scan Again", action: back).accessibilityIdentifier("pairing-back")
        case .keyRefused:
            Text("\(name) took the code but refused this iPhone's key.")
            retry
        case .presenceNeeded:
            Text("Face ID, Touch ID or the passcode is needed to use this iPhone's key.")
            retry
        case .hostKeyNotInCode(let presented):
            VStack(alignment: .leading, spacing: 10) {
                Text("Another ssh server may have answered").font(.headline).foregroundStyle(.red)
                Text("The server at \(pairing.code.host), port \(String(pairing.code.port)), has a key this code does not list, "
                     + "so the connection is refused.")
                Text("Check the address and port on the host, and the network or VPN this iPhone uses now. "
                     + "Then show a new code on the host using an address this iPhone can reach, and scan it.")
                Text("Key presented: \(presented)").font(.footnote).foregroundStyle(.secondary)
            }
            Button("Scan Again", action: back).accessibilityIdentifier("pairing-back")
        case .hostKeyChanged(let presented):
            Text("The host's identity changed during pairing: it now presents another key (\(presented)). "
                 + "The connection is refused; scan a new code from the host itself.")
                .foregroundStyle(.red)
            Button("Scan Again", action: back).accessibilityIdentifier("pairing-back")
        case .waitingForNetwork:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Reaching **\(pairing.code.host)**")
                }
                Text("If iOS asks to find devices on your local network, tap Allow.").foregroundStyle(.secondary)
            }
        case .unreachable(let failure):
            Text(Self.message(failure, host: pairing.code.host, port: pairing.code.port))
            retry
            if failure == .unreachable {
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
                    .accessibilityIdentifier("pairing-settings")
            }
        case .failed(let reason):
            Text("Pairing with \(name) failed: \(reason)")
            retry
        case .duplicate(let existing):
            Text("\(existing) is already added. Remove it first to pair it again.")
            Button("Back", action: back)
        case .paired:
            EmptyView()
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
