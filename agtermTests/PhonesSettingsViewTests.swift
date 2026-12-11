import agtermCore
import AppKit
import Foundation
import Testing
@testable import agterm

/// ProbeGate holds a probe until opened and says whether one is waiting.
private final class ProbeGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var held = false

    var isHolding: Bool { lock.withLock { held } }

    func pass() {
        lock.withLock { held = true }
        semaphore.wait()
        semaphore.signal()
    }

    func open() { semaphore.signal() }
}

@MainActor
struct PhonesSettingsViewTests {
    nonisolated static let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El"
    nonisolated static let inviteKey = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    QyNTUxOQAAACA6syWosz8iBLlkmsiVmQ+ixXnrCm0Fw3S5TH8koLK2QgAAAIjIhbFIyIWx
    SAAAAAtzc2gtZWQyNTUxOQAAACA6syWosz8iBLlkmsiVmQ+ixXnrCm0Fw3S5TH8koLK2Qg
    AAAEAtBrigA88LXhvB+7ojwvVOZMzKXX963M/8RL75JtXWxDqzJaizPyIEuWSayJWZD6LF
    eesKbQXDdLlMfySgsrZCAAAAAAECAwQF
    -----END OPENSSH PRIVATE KEY-----

    """
    nonisolated static let held = "10.9.9.9"

    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phones-tab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("keys"), withIntermediateDirectories: true)
        try Data("\(Self.hostKey) root@host\n".utf8).write(to: root.appendingPathComponent("keys/ssh_host_ed25519_key.pub"))
    }

    private var file: URL { root.appendingPathComponent("home/.ssh/authorized_keys") }

    private var inviteRows: Int {
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").filter { $0.contains("agterm-pairing:") }.count
    }

    // `gate` holds only the sshd query for `held`, so another address's code is issued while that one waits
    private func settings(listening: Bool = true, redeemer: String? = "/opt/agterm/agtermctl",
                          gate: ProbeGate? = nil) -> PhonesSettings {
        let identity = HostIdentity(user: "me", home: root.appendingPathComponent("home").path,
                                    keyDirectory: root.appendingPathComponent("keys").path) { argv in
            if argv.contains(where: { $0.contains("laddr=\(Self.held)") }) { gate?.pass() }
            switch argv[0] {
            case "sshd" where argv.last?.hasPrefix("user=me,lport=2222") == true:
                return .init(status: 0, stdout: Data("port 2222\nauthorizedkeysfile .ssh/phones\npermittunnel no\n".utf8))
            case "sshd":
                return .init(status: 0, stdout: Data("port 22\nauthorizedkeysfile .ssh/authorized_keys\npermittunnel no\n".utf8))
            case "ssh-keyscan": return .init(status: 0, stdout: Data((listening ? "host \(Self.hostKey)\n" : "").utf8))
            case "ssh-keygen" where argv.contains("-t"):
                try? Data(Self.inviteKey.utf8).write(to: URL(fileURLWithPath: argv[argv.count - 1]))
                return .init(status: 0, stdout: Data())
            case "ssh-keygen": return .init(status: 0, stdout: Data("256 SHA256:hostfp root@host (ED25519)\n".utf8))
            default: return nil
            }
        }
        return PhonesSettings(store: AuthorizedPhones(file: file), identity: identity, redeemer: redeemer, invites: LiveInvites())
    }

    private func issued(_ settings: PhonesSettings) async throws -> PairingInvite {
        guard case .issued(_, let invite) = await settings.invite(address: "mac.local", port: 22, through: settings.system) else { throw CancellationError() }
        return invite
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func aCopiedCodeIsMarkedConcealedSoClipboardHistoryKeepsNoCopy() {
        let pasteboard = NSPasteboard(name: .init("phones-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let code = PairingCode(host: "mac.local", user: "me", fingerprints: ["SHA256:abc"], inviteSeed: Data(repeating: 7, count: 32))

        code.copy(to: pasteboard)

        #expect(pasteboard.string(forType: .string) == code.url)
        #expect(pasteboard.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
    }

    @Test func aCodeAnOlderAttemptReceivesLateIsRemovedAndNeverShown() async throws {
        let gate = ProbeGate()
        let settings = settings(gate: gate)
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let older = Task { await model.show(address: Self.held, port: 22) }
        #expect(await eventually { gate.isHolding })
        let newer = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued(let code, _) = model.step { code.host == "mac.local" } else { false } })
        let shown = model.step

        gate.open()
        await older.value

        #expect(model.step == shown)
        #expect(inviteRows == 1)
        await model.close()
        await newer.value
        #expect(inviteRows == 0)
    }

    @Test func aCodeWhoseRemovalFailedIsRevokedAtQuit() async throws {
        let settings = settings()
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let showing = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })
        let directory = file.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        await model.close()
        await showing.value
        #expect(inviteRows == 1)
        #expect(settings.invites.ids.count == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)

        settings.invites.revokeAll()

        #expect(inviteRows == 0)
        #expect(settings.invites.ids.isEmpty)
    }
}
