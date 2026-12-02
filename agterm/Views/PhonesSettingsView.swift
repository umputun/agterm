import agtermCore
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// PhonesSettings is the Phones tab's state: the phones installed in `authorized_keys`, whether anything answers ssh
/// here, and the add and remove steps. Every file edit and ssh probe runs off the main actor.
@MainActor @Observable
final class PhonesSettings {
    private(set) var phones: [AuthorizedPhone] = []
    /// unansweredPort is sshd's port when no ssh server answered on it at 127.0.0.1, nil when one did.
    private(set) var unansweredPort: Int?
    /// installing is true while an install runs; the sheet cannot be dismissed then, since the write would still land.
    private(set) var installing = false
    /// note is the last failure or warning the tab shows, nil when there is none.
    var note: String?

    /// Endpoint is what the phone would meet at one address and port: the pairing code or why there is none, and why
    /// sshd would not use the installed entry there.
    struct Endpoint: Equatable {
        let pairing: HostIdentity.Pairing
        let keysFileRefusal: String?
    }

    let store: AuthorizedPhones
    let identity: HostIdentity

    init(store: AuthorizedPhones, identity: HostIdentity) {
        self.store = store
        self.identity = identity
    }

    static func live() -> PhonesSettings {
        let identity = HostIdentity.current()
        return PhonesSettings(store: AuthorizedPhones(file: identity.defaultKeysFile), identity: identity)
    }

    func refresh() async {
        let (store, identity) = (store, identity)
        let (listed, unanswered) = await Self.offMain {
            let listed = Result { try store.list() }
            let port = identity.config()?.ports.first ?? 22
            return (listed, identity.answers(address: "127.0.0.1", port: port) ? nil : Optional(port))
        }
        unansweredPort = unanswered
        switch listed {
        case .success(let list): phones = list
        case .failure(let error): note = Self.message(error)
        }
    }

    /// install adds the pasted key; nil with `note` set when it was refused. Whether sshd reads the file is checked per
    /// endpoint when the code is shown, since the port is picked after this.
    func install(_ pasted: String, name: String) async -> AuthorizedPhones.Addition? {
        let store = store
        installing = true
        defer { installing = false }
        let result = await Self.offMain { Result { try store.install(pasted, name: name) } }
        await refresh()
        switch result {
        case .success(let addition):
            note = nil
            return addition
        case .failure(let error):
            note = Self.message(error)
            return nil
        }
    }

    func remove(_ phone: AuthorizedPhone) async {
        let store = store
        let result = await Self.offMain { Result { try store.remove(phone.id) } }
        await refresh()
        switch result {
        case .success(let removal?) where removal.keyRemainsElsewhere:
            note = "\(phone.name)'s key is still in \(store.file.path) on a line agterm did not write, so it can still log in."
        case .success: note = nil
        case .failure(let error): note = Self.message(error)
        }
    }

    /// endpointChoices are the addresses a phone could dial and sshd's own port, which the code view starts from.
    func endpointChoices() async -> (addresses: [String], port: Int) {
        let identity = identity
        return await Self.offMain { (identity.addresses(), identity.config()?.ports.first ?? 22) }
    }

    func endpoint(address: String, port: Int) async -> Endpoint {
        let (store, identity) = (store, identity)
        return await Self.offMain {
            let config = identity.config(address: address, port: port)
            return Endpoint(pairing: identity.pairing(address: address, port: port, config: config),
                            keysFileRefusal: identity.keysFileRefusal(store.file, config: config))
        }
    }

    // blocking file and process work gets its own thread: a probe holds it for seconds, too long for the shared pool
    private nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let worker: @Sendable () -> Void = { continuation.resume(returning: work()) }
            Thread.detachNewThread(worker)
        }
    }

    private static func message(_ error: any Error) -> String {
        switch error {
        case let refusal as AuthorizedPhones.InstallRefusal: refusal.description
        case let failure as AuthorizedPhones.Failure: failure.message
        default: error.localizedDescription
        }
    }
}

/// Phones tab: the phones allowed to reach this Mac over ssh, Add Phone… and Remove.
struct PhonesSettingsView: View {
    @State private var settings: PhonesSettings
    @State private var adding = false

    init(settings: @autoclosure @escaping () -> PhonesSettings = PhonesSettings.live()) {
        _settings = State(wrappedValue: settings())
    }

    var body: some View {
        Form {
            if let port = settings.unansweredPort {
                Section {
                    HStack {
                        Text("No ssh server answers at 127.0.0.1 port \(String(port)).")
                        Spacer()
                        Button("Open Sharing Settings…") { NSWorkspace.shared.open(Self.sharingSettings) }
                    }
                    .accessibilityIdentifier("settings-phones-remote-login")
                }
            }
            Section {
                if settings.phones.isEmpty {
                    Text("No phones").foregroundStyle(.secondary)
                }
                ForEach(settings.phones, id: \.id) { phone in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(phone.name)
                            Text("paired \(Self.pairedText(phone.paired))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") { Task { await settings.remove(phone) } }
                            .accessibilityIdentifier("settings-phones-remove-\(phone.id.uuidString.lowercased())")
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Phone…") { adding = true }
                        .accessibilityIdentifier("settings-phones-add")
                }
            } header: {
                Text("Phones")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let note = settings.note {
                        Text(note).foregroundStyle(.red).accessibilityIdentifier("settings-phones-note")
                    }
                    Text("Remove stops new logins with that phone's key; an open connection ends when the phone closes it.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
        .formStyle(.grouped)
        .task { await settings.refresh() }
        .sheet(isPresented: $adding) { AddPhoneSheet(settings: settings) }
    }

    private static let sharingSettings = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension")!

    // the entry's `yyyy-mm-dd`, shown as a date without moving it across a time zone
    static func pairedText(_ day: String) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .current
        let parse = Date.ISO8601FormatStyle(timeZone: utc).year().month().day()
        guard let date = try? parse.parse(day) else { return day }
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = utc
        return date.formatted(style)
    }
}

/// AddPhoneSheet takes the phone's public key and a name, installs it, then shows the pairing code for the address and
/// port picked here.
private struct AddPhoneSheet: View {
    let settings: PhonesSettings
    @Environment(\.dismiss) private var dismiss
    @State private var key = AddPhoneSheet.pastedKey()
    @State private var name = "iPhone"
    @State private var installed: AuthorizedPhones.Addition?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let installed {
                PairingCodeView(settings: settings, installed: installed)
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text("The phone's public key").font(.headline)
                TextEditor(text: $key)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 72)
                    .accessibilityIdentifier("settings-phones-key")
                TextField("Name", text: $name).accessibilityIdentifier("settings-phones-name")
                Text("Installs one restricted entry in ~/.ssh/authorized_keys: no port forwarding, no agent forwarding.")
                    .font(.caption).foregroundStyle(.secondary)
                if let note = settings.note {
                    Text(note).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(settings.installing)
                    Button("Install") { Task { installed = await settings.install(key, name: name) } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(settings.installing || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("settings-phones-install")
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(settings.installing)
        .onAppear { settings.note = nil }
    }

    // the clipboard prefills only a key that would install
    private static func pastedKey() -> String {
        guard let text = NSPasteboard.general.string(forType: .string), (try? PhoneKey.parse(text)) != nil else { return "" }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// PairingCodeView shows the code a phone scans for the chosen address and port, or why there is none.
private struct PairingCodeView: View {
    let settings: PhonesSettings
    let installed: AuthorizedPhones.Addition
    @State private var addresses: [String] = []
    @State private var address = ""
    @State private var port = 22
    @State private var endpoint: PhonesSettings.Endpoint?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(installedText).font(.headline)
            HStack {
                Picker("Address", selection: $address) {
                    ForEach(addresses, id: \.self) { Text($0).tag($0) }
                }
                TextField("Port", value: $port, format: .number.grouping(.never)).frame(width: 64)
            }
            if !(1...65535).contains(port) {
                Text("The port must be 1 to 65535.").foregroundStyle(.red)
            } else if let refusal = endpoint?.keysFileRefusal {
                Text("No pairing code: \(refusal), so the phone's key would not be used there.").foregroundStyle(.red)
                    .accessibilityIdentifier("settings-phones-unconfirmed")
            } else if let pairing = endpoint?.pairing {
                pairingView(pairing)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            let choices = await settings.endpointChoices()
            addresses = choices.addresses
            address = addresses.first ?? "localhost"
            port = choices.port
        }
        .task(id: "\(address):\(port)") {
            endpoint = nil
            guard !address.isEmpty, (1...65535).contains(port) else { return }
            let probed = await settings.endpoint(address: address, port: port)
            // the detached probe outlives this task's cancellation, so an older endpoint's answer arrives late
            guard !Task.isCancelled else { return }
            endpoint = probed
        }
    }

    @ViewBuilder
    private func pairingView(_ pairing: HostIdentity.Pairing) -> some View {
        switch pairing {
        case .code(let code):
            HStack(alignment: .top, spacing: 12) {
                if let image = Self.qrImage(code.url) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 160, height: 160)
                        .accessibilityLabel("Pairing code")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Scan this on the phone.")
                    Text(code.url).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .accessibilityIdentifier("settings-phones-code")
                    Button("Copy Code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.url, forType: .string)
                    }
                }
            }
        case let .unconfirmed(reason, fingerprints):
            Text("No pairing code: \(reason.message).").foregroundStyle(.secondary)
                .accessibilityIdentifier("settings-phones-unconfirmed")
            if !fingerprints.isEmpty {
                Text("Enter the address by hand and check the phone shows one of this Mac's keys:").font(.caption)
                ForEach(fingerprints, id: \.self) {
                    Text($0).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
    }

    private var installedText: String {
        switch installed {
        case .added(let phone): "Installed \(phone.name)"
        case .alreadyAdded(let phone): "\(phone.name) was already installed"
        }
    }

    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
