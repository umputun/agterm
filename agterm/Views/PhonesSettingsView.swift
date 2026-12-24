import agtermCore
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// PhonesSettings is the Phones tab's state: the phones installed in `authorized_keys`, whether anything answers ssh
/// here, pairing codes and removal. Every file edit and ssh probe runs off the main actor.
@MainActor @Observable
final class PhonesSettings {
    struct Endpoint: Equatable, Sendable {
        let address: String
        let port: Int
    }

    /// Pairing is the sshd one Add Phone sheet pairs through, resolved once when it opens; a nil port takes the one
    /// that sshd reports.
    struct Pairing: Identifiable {
        let id = UUID()
        let identity: HostIdentity
        let port: Int?
    }

    private(set) var phones: [AuthorizedPhone] = []
    /// unanswered is the endpoint the tab checked when no ssh server answered there, nil when one did.
    private(set) var unanswered: Endpoint?
    /// setupProblem is why the chosen non-standard sshd cannot be used, as of the last check; Add Phone stays off.
    private(set) var setupProblem: String?
    /// note is the last failure or warning the tab shows, nil when there is none.
    var note: String?
    private var server = PairingSshd()

    let store: AuthorizedPhones
    let system: HostIdentity
    /// redeemer is the bundled agtermctl a pairing login runs; nil in a build without it.
    let redeemer: String?
    let invites: LiveInvites
    private var refreshes = 0

    init(store: AuthorizedPhones, identity: HostIdentity, redeemer: String?, invites: LiveInvites = .shared) {
        self.store = store
        self.system = identity
        self.redeemer = redeemer
        self.invites = invites
    }

    static func live() -> PhonesSettings {
        let identity = HostIdentity.current()
        return PhonesSettings(store: AuthorizedPhones(file: identity.defaultKeysFile), identity: identity,
                              redeemer: CLIInstaller.bundledTool?.resolvingSymlinksInPath().path)
    }

    var usesSystemSshd: Bool { !server.enabled }

    /// select takes a newly saved server choice and validates it; the last probe's result goes with the old choice, and
    /// the next `refresh` probes the new one.
    func select(_ server: PairingSshd) {
        self.server = server
        refreshes += 1
        unanswered = nil
        _ = pairing()
    }

    /// pairing resolves the chosen sshd for one sheet; nil, with `setupProblem` set, when it cannot be used.
    func pairing() -> Pairing? {
        switch server.resolved {
        case .system:
            setupProblem = nil
            return Pairing(identity: system, port: nil)
        case .custom(let selection):
            setupProblem = nil
            return Pairing(identity: system.serving(sshd: selection.program, config: selection.config), port: selection.port)
        case .invalid(let problem):
            setupProblem = problem
            return nil
        }
    }

    func refresh() async {
        refreshes += 1
        let (store, pairing, onLoopback, refresh) = (store, pairing(), usesSystemSshd, refreshes)
        let (identity, port) = (pairing?.identity, pairing?.port)
        let (listed, unanswered) = await Self.offMain {
            let listed = Result { try store.list() }
            guard let identity else { return (listed, Endpoint?.none) }
            // the system sshd is checked on loopback; a non-standard one where the add sheet starts, which may be
            // the only address it listens on
            let endpoint = Endpoint(address: onLoopback ? "127.0.0.1" : identity.addresses().first ?? "127.0.0.1",
                                    port: port ?? identity.config()?.ports.first ?? 22)
            return (listed, identity.answers(address: endpoint.address, port: endpoint.port) ? nil : endpoint)
        }
        guard refresh == refreshes else { return }
        self.unanswered = unanswered
        switch listed {
        case .success(let list): phones = list
        case .failure(let error): note = Self.message(error)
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

    func endpointChoices(for pairing: Pairing) async -> (addresses: [String], port: Int) {
        let (identity, port) = (pairing.identity, pairing.port)
        return await Self.offMain { (identity.addresses(), port ?? identity.config()?.ports.first ?? 22) }
    }

    func invite(address: String, port: Int, through identity: HostIdentity) async -> HostIdentity.Invitation {
        guard let redeemer else { return .refused("\(CLIInstall.toolName) is not bundled in this build") }
        let store = store
        let invitation = await Self.offMain { identity.invite(address: address, port: port, store: store, redeemer: redeemer) }
        if case .issued(_, let invite) = invitation { invites.hold(invite.id, in: store) }
        return invitation
    }

    /// cancelInvite removes `invite`'s login. When that fails it returns why and how long the code stays valid, and
    /// leaves the same as the tab's note, which outlives the sheet.
    func cancelInvite(_ invite: PairingInvite) async -> String? {
        let store = store
        let result = await Self.offMain { Result { try store.removeInvite(invite.id) } }
        guard case .failure(let error) = result else {
            invites.release(invite.id)
            return nil
        }
        let until = invite.expires.formatted(date: .omitted, time: .shortened)
        let failure = "a pairing code could not be removed (\(Self.message(error))), so it stays valid until \(until)"
        note = "A" + failure.dropFirst() + "."
        return failure
    }

    /// dropInvite removes an expired invite's line; sshd and redeem already refuse it, so a failure leaves only a dead line.
    func dropInvite(_ id: UUID) async {
        let store = store
        await Self.offMain { _ = try? store.removeInvite(id) }
        invites.release(id)
    }

    /// inviteState is what became of invite `id`; nil when the keys file cannot be read.
    func inviteState(_ id: UUID) async -> AuthorizedPhones.InviteState? {
        let store = store
        return await Self.offMain { try? store.inviteState(id) }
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
        case let failure as AuthorizedPhones.Failure: failure.message
        default: error.localizedDescription
        }
    }
}

struct PhonesSettingsView: View {
    let model: SettingsModel
    @State private var settings: PhonesSettings
    @State private var adding: PhonesSettings.Pairing?

    init(model: SettingsModel, settings: @autoclosure @escaping () -> PhonesSettings = PhonesSettings.live()) {
        self.model = model
        _settings = State(wrappedValue: settings())
    }

    var body: some View {
        Form {
            // a non-standard server reports this in its own footer: inserting a section here takes focus from the port field
            if settings.usesSystemSshd, let endpoint = settings.unanswered {
                Section {
                    HStack {
                        Text(Self.unansweredText(endpoint))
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
                    Button("Add Phone…") { adding = settings.pairing() }
                        .disabled(settings.setupProblem != nil)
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
            sshServerSection
            Section {
                Toggle(isOn: phonesUseTheme) {
                    Text("Use this Mac's theme on phones")
                        .help("Phones show sessions in the theme and cursor this Mac uses. Off, a phone follows its own light or dark mode")
                }
                .accessibilityIdentifier("settings-phones-theme")
            } header: {
                Text("Appearance")
            }
            Section {
                Picker(selection: idleMinutes) {
                    Text("Off").tag(Int?.none)
                    ForEach(MacActivity.idleChoices, id: \.self) { minutes in
                        Text("\(minutes) minutes").tag(Int?.some(minutes))
                    }
                } label: {
                    Text("Inactivity timer")
                        .help("Also count this Mac as away after this long without keyboard or mouse input. Off leaves it to the lock and display sleep")
                }
                .accessibilityIdentifier("settings-phones-idle")
            } header: {
                Text("Alerts")
            }
        }
        .formStyle(.grouped)
        .task(id: model.settings.pairingSshd) {
            settings.select(model.settings.pairingSshd ?? PairingSshd())
            // each keystroke in the port field saves, and a probe per prefix would dial ports the user never meant
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await settings.refresh()
        }
        // turning Remote Login on or repairing an sshd file saves nothing here, so activation rechecks a shown warning.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard settings.unanswered != nil || settings.setupProblem != nil else { return }
            Task { await settings.refresh() }
        }
        .sheet(item: $adding) { AddPhoneSheet(settings: settings, pairing: $0) }
    }

    private var sshServerSection: some View {
        Section {
            Toggle(isOn: serverField(\.enabled)) {
                Text("Use a non-standard ssh server")
                    .help("Pair through an sshd other than the one Remote Login runs, such as Homebrew's OpenSSH")
            }
            .accessibilityIdentifier("settings-phones-sshd-enabled")
            if server.enabled {
                pathRow(.program)
                pathRow(.config)
                TextField(text: serverField(\.port), prompt: Text("from config")) {
                    Text("Port").help("The port phones dial, when sshd takes it from -p or a ListenAddress")
                }
                .accessibilityIdentifier("settings-phones-sshd-port")
            }
        } header: {
            Text("Non-standard ssh server")
        } footer: {
            if server.enabled {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem = settings.setupProblem {
                        Text(problem).foregroundStyle(.red).accessibilityIdentifier("settings-phones-sshd-problem")
                    }
                    if let endpoint = settings.unanswered {
                        Text(Self.unansweredText(endpoint)).accessibilityIdentifier("settings-phones-sshd-unanswered")
                    }
                    Text("Pairing checks this config's settings, so it must be the one the server runs.")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }

    private var server: PairingSshd { model.settings.pairingSshd ?? PairingSshd() }

    private func serverField<Value>(_ field: WritableKeyPath<PairingSshd, Value>) -> Binding<Value> {
        Binding(get: { server[keyPath: field] }, set: { model.setPairingSshd(field: field, to: $0) })
    }

    private struct PathField {
        static var program: PathField {
            PathField(label: "Program", field: \.program, unset: "Not set", reset: "Clear", directory: "/opt/homebrew/sbin",
                      help: "The sshd that serves the port phones dial")
        }
        static var config: PathField {
            PathField(label: "Config", field: \.config, unset: "sshd's own", reset: "Use Default", directory: "/opt/homebrew/etc/ssh",
                      help: "The config file that sshd runs with, if it is started with -f")
        }

        let label: String
        let field: WritableKeyPath<PairingSshd, String>
        let unset: String
        let reset: String
        let directory: String
        let help: String
    }

    private func pathRow(_ row: PathField) -> some View {
        let path = server[keyPath: row.field]
        let id = "settings-phones-sshd-\(row.label.lowercased())"
        return LabeledContent {
            HStack {
                Text(path.isEmpty ? row.unset : path)
                    .font(.system(size: 12).monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .accessibilityIdentifier(id)
                Button("Choose…") { chooseFile(for: row) }
                if !path.isEmpty {
                    Button(row.reset) { model.setPairingSshd(field: row.field, to: "") }
                        .accessibilityIdentifier("\(id)-reset")
                }
            }
        } label: {
            Text(row.label).help(row.help)
        }
    }

    private func chooseFile(for row: PathField) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        let current = server[keyPath: row.field]
        panel.directoryURL = URL(fileURLWithPath: current.isEmpty ? row.directory : (current as NSString).deletingLastPathComponent)
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url.path != current else {
            // an equal value saves nothing new, so the tab's task does not rerun, and the file may have been repaired since
            settings.select(server)
            Task { await settings.refresh() }
            return
        }
        model.setPairingSshd(field: row.field, to: url.path)
    }

    private var phonesUseTheme: Binding<Bool> {
        Binding(get: { model.settings.phonesUseTheme == true }, set: { model.setPhonesUseTheme($0) })
    }

    private var idleMinutes: Binding<Int?> {
        Binding(get: { model.settings.effectiveMacIdleMinutes }, set: { model.setMacIdleMinutes($0) })
    }

    private static func unansweredText(_ endpoint: PhonesSettings.Endpoint) -> String {
        "No ssh server answers at \(endpoint.address) port \(endpoint.port)."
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

/// LiveInvites holds the pairing invites the app issued until it sees them used, ended or removed, so quitting can
/// revoke a code still on screen or one whose removal is still running or failed.
@MainActor
final class LiveInvites {
    static let shared = LiveInvites()

    private var held: [UUID: AuthorizedPhones] = [:]

    var ids: Set<UUID> { Set(held.keys) }

    func hold(_ id: UUID, in store: AuthorizedPhones) { held[id] = store }

    func release(_ id: UUID) { held[id] = nil }

    /// revokeAll removes every held invite's line before it returns; one that cannot be removed stays held.
    func revokeAll() {
        for (id, store) in held where (try? store.removeInvite(id)) != nil {
            held[id] = nil
        }
    }
}

/// AddPhoneModel runs the Add Phone sheet's code: one live invite at a time, replaced when the address changes and
/// removed when the sheet closes. Each show or close starts a new attempt; a result an older attempt receives is
/// dropped, and an invite it was issued is removed.
@MainActor @Observable
final class AddPhoneModel {
    enum Step: Equatable {
        case preparing
        case issued(PairingCode, PairingInvite)
        case refused(String)
        case expired
        /// closed is a code that ended without adding a phone: used by a phone already added, or removed elsewhere.
        case closed
        case added(String)
    }

    private(set) var step = Step.preparing
    @ObservationIgnored private var live: PairingInvite?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private let settings: PhonesSettings
    @ObservationIgnored private let identity: HostIdentity
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let poll: Duration

    init(settings: PhonesSettings, identity: HostIdentity, now: @escaping () -> Date = Date.init, poll: Duration = .seconds(1)) {
        self.settings = settings
        self.identity = identity
        self.now = now
        self.poll = poll
    }

    /// show replaces the code on screen with a new one for `address` and follows it until a phone uses it or it expires.
    /// A previous code that cannot be removed stops it, since two codes would then be valid.
    func show(address: String, port: Int) async {
        attempt += 1
        let mine = attempt
        step = .preparing
        if let previous = live {
            if let failure = await settings.cancelInvite(previous) {
                if mine == attempt { step = .refused(failure) }
                return
            }
            if live?.id == previous.id { live = nil }
        }
        guard mine == attempt else { return }
        switch await settings.invite(address: address, port: port, through: identity) {
        case let .issued(code, invite):
            guard mine == attempt else {
                _ = await settings.cancelInvite(invite)
                return
            }
            live = invite
            step = .issued(code, invite)
            await watch(invite, mine)
        case .refused(let reason):
            if mine == attempt { step = .refused(reason) }
        }
    }

    /// close voids every attempt in flight and removes the live invite.
    func close() async {
        attempt += 1
        guard let invite = live else { return }
        live = nil
        _ = await settings.cancelInvite(invite)
    }

    // past the deadline the invite is removed under the file lock before its state is read, so a redeem that committed
    // first shows as added and none lands after
    private func watch(_ invite: PairingInvite, _ mine: Int) async {
        while mine == attempt, !Task.isCancelled {
            let expired = now() >= invite.expires
            if expired { await settings.dropInvite(invite.id) }
            let state = await settings.inviteState(invite.id)
            guard mine == attempt else { return }
            if case .added(let phone)? = state {
                settings.invites.release(invite.id)
                finish(.added(phone.name))
                await settings.refresh()
                return
            }
            if expired {
                finish(.expired)
                return
            }
            if state == .gone {
                settings.invites.release(invite.id)
                finish(.closed)
                return
            }
            try? await Task.sleep(for: poll)
        }
    }

    private func finish(_ step: Step) {
        live = nil
        self.step = step
    }
}

/// AddPhoneSheet shows a one-scan pairing code as soon as it opens and switches to the phone's name once the phone has
/// used it. Closing it before then removes the code's login.
private struct AddPhoneSheet: View {
    let settings: PhonesSettings
    let pairing: PhonesSettings.Pairing
    @Environment(\.dismiss) private var dismiss
    @State private var model: AddPhoneModel
    @State private var addresses: [String] = []
    @State private var address = ""
    @State private var port = 22
    @State private var attempt = 0

    init(settings: PhonesSettings, pairing: PhonesSettings.Pairing) {
        self.settings = settings
        self.pairing = pairing
        _model = State(wrappedValue: AddPhoneModel(settings: settings, identity: pairing.identity))
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("Add Phone").font(.headline)
            if case .added(let name) = model.step {
                doneView("**\(name)** was added. It can now open your sessions.")
            } else {
                codeView
            }
            HStack {
                Spacer()
                if case .added = model.step {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("settings-phones-done")
                } else {
                    Button("Copy Code") { issuedCode?.copy(to: .general) }
                        .disabled(issuedCode == nil)
                        .accessibilityIdentifier("settings-phones-copy")
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(20)
        .frame(width: 400)
        .task {
            let choices = await settings.endpointChoices(for: pairing)
            addresses = choices.addresses.isEmpty ? ["localhost"] : choices.addresses
            port = choices.port
            address = addresses[0]
        }
        .task(id: "\(address)#\(attempt)") {
            guard !address.isEmpty else { return }
            await model.show(address: address, port: port)
        }
        .onDisappear { Task { await model.close() } }
    }

    private var codeView: some View {
        VStack(spacing: 12) {
            Text("Open agterm on your iPhone, tap **+**, and point the camera at this code.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            qrSquare
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text("Connects to").fixedSize()
                    Picker("Address", selection: $address) {
                        ForEach(addresses, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("settings-phones-address")
                }
                Text("port \(String(port)) as \(pairing.identity.user)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            statusLine.font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var qrSquare: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(.white)
            switch model.step {
            case .issued(let code, _):
                if let image = PairingQR.image(code.url) {
                    Image(nsImage: image).interpolation(.none).resizable().padding(10)
                        .accessibilityLabel("Pairing code")
                        .accessibilityIdentifier("settings-phones-qr")
                }
            case .preparing:
                ProgressView().controlSize(.small)
            default:
                Image(systemName: "qrcode").font(.system(size: 64)).foregroundStyle(.quaternary)
            }
        }
        .frame(width: 200, height: 200)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch model.step {
        case .issued(_, let invite):
            VStack(spacing: 4) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Code expires in \(Self.remaining(until: invite.expires, now: context.date)) and works once.")
                }
                Text("Anyone who scans it before then can add a phone to your account.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .preparing:
            Text("Preparing the code…").foregroundStyle(.secondary)
        case .refused(let reason):
            Text("No pairing code: \(reason).").foregroundStyle(.red)
                .accessibilityIdentifier("settings-phones-unconfirmed")
        case .expired:
            renew("This code expired.")
        case .closed:
            renew("This code can no longer be used, and no phone was added with it.")
        case .added:
            EmptyView()
        }
    }

    private func renew(_ text: String) -> some View {
        VStack(spacing: 6) {
            Text(text).foregroundStyle(.secondary).accessibilityIdentifier("settings-phones-ended")
            Button("Show New Code") { attempt += 1 }.accessibilityIdentifier("settings-phones-renew")
        }
    }

    private func doneView(_ text: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text(text)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("settings-phones-added")
        }
        .padding(.vertical, 24)
    }

    private var issuedCode: PairingCode? {
        guard case .issued(let code, _) = model.step else { return nil }
        return code
    }

    static func remaining(until deadline: Date, now: Date) -> String {
        let seconds = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

extension PairingCode {
    /// copy puts the code's URL on `pasteboard` marked concealed (nspasteboard.org), so clipboard managers keep no
    /// copy of the invite key it carries.
    func copy(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(url, forType: .string)
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
    }
}

/// PairingQR draws a pairing code as a QR image.
enum PairingQR {
    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
