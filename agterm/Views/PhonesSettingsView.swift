import agtermCore
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// PhonesSettings is the Phones tab's state: the phones installed in `authorized_keys`, whether anything answers ssh
/// here, pairing codes and removal. Every file edit and ssh probe runs off the main actor.
@MainActor @Observable
final class PhonesSettings {
    private(set) var phones: [AuthorizedPhone] = []
    /// unansweredPort is sshd's port when no ssh server answered on it at 127.0.0.1, nil when one did.
    private(set) var unansweredPort: Int?
    /// note is the last failure or warning the tab shows, nil when there is none.
    var note: String?

    let store: AuthorizedPhones
    let identity: HostIdentity
    /// redeemer is the bundled agtermctl a pairing login runs; nil in a build without it.
    let redeemer: String?
    let invites: LiveInvites

    init(store: AuthorizedPhones, identity: HostIdentity, redeemer: String?, invites: LiveInvites = .shared) {
        self.store = store
        self.identity = identity
        self.redeemer = redeemer
        self.invites = invites
    }

    static func live() -> PhonesSettings {
        let identity = HostIdentity.current()
        return PhonesSettings(store: AuthorizedPhones(file: identity.defaultKeysFile), identity: identity,
                              redeemer: CLIInstaller.bundledTool?.resolvingSymlinksInPath().path)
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

    func invite(address: String, port: Int) async -> HostIdentity.Invitation {
        guard let redeemer else { return .refused("\(CLIInstall.toolName) is not bundled in this build") }
        let (store, identity) = (store, identity)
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
    @State private var adding = false

    init(model: SettingsModel, settings: @autoclosure @escaping () -> PhonesSettings = PhonesSettings.live()) {
        self.model = model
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
        .task { await settings.refresh() }
        .sheet(isPresented: $adding) { AddPhoneSheet(settings: settings) }
    }

    private var idleMinutes: Binding<Int?> {
        Binding(get: { model.settings.effectiveMacIdleMinutes }, set: { model.setMacIdleMinutes($0) })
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
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let poll: Duration

    init(settings: PhonesSettings, now: @escaping () -> Date = Date.init, poll: Duration = .seconds(1)) {
        self.settings = settings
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
        switch await settings.invite(address: address, port: port) {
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
    @Environment(\.dismiss) private var dismiss
    @State private var model: AddPhoneModel
    @State private var addresses: [String] = []
    @State private var address = ""
    @State private var port = 22
    @State private var attempt = 0

    init(settings: PhonesSettings) {
        self.settings = settings
        _model = State(wrappedValue: AddPhoneModel(settings: settings))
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
            let choices = await settings.endpointChoices()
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
            HStack(spacing: 6) {
                Text("Connects to")
                Picker("Address", selection: $address) {
                    ForEach(addresses, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("settings-phones-address")
                Text("port \(String(port)) as \(settings.identity.user)")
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
