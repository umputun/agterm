import agtermCore
import AppKit
import Foundation
import Testing
@testable import agterm

private final class ScanLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func add(_ line: String) { lock.withLock { recorded.append(line) } }
    var lines: [String] { lock.withLock { recorded } }
}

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
    static let p256 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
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

    @Test func aRedeemedInviteListsThePhoneAndRemoveTakesItAway() async throws {
        let settings = settings()
        await settings.refresh()
        #expect(settings.phones.isEmpty)
        #expect(settings.unanswered == nil)
        let invite = try await issued(settings)
        #expect(await settings.inviteState(invite.id) == .pending)

        _ = try settings.store.redeem(invite.id, key: try PhoneKey.parse(Self.p256), name: "Pocket")

        guard case .added(let phone)? = await settings.inviteState(invite.id) else { throw CancellationError() }
        await settings.refresh()
        #expect(settings.phones == [phone])
        await settings.remove(phone)
        #expect(settings.phones.isEmpty)
        #expect(settings.note == nil)
    }

    @Test func cancelRemovesTheInviteAndABuildWithoutTheToolRefuses() async throws {
        let settings = settings()
        let invite = try await issued(settings)
        #expect(await settings.cancelInvite(invite) == nil)
        #expect(await settings.inviteState(invite.id) == .gone)
        #expect(await self.settings(redeemer: nil).invite(address: "mac.local", port: 22, through: settings.system)
            == .refused("agtermctl is not bundled in this build"))
    }

    @Test func aCodeThatCannotBeRemovedSaysHowLongItStaysValid() async throws {
        let settings = settings()
        let invite = try await issued(settings)
        let directory = file.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }

        let failure = try #require(await settings.cancelInvite(invite))

        #expect(failure.hasPrefix("a pairing code could not be removed ("))
        #expect(failure.hasSuffix("so it stays valid until \(invite.expires.formatted(date: .omitted, time: .shortened))"))
        #expect(settings.note == "A" + failure.dropFirst() + ".")
    }

    @Test func removingAKeyThatStaysOnAForeignLineSaysItCanStillLogIn() async throws {
        let settings = settings()
        let invite = try await issued(settings)
        _ = try settings.store.redeem(invite.id, key: try PhoneKey.parse(Self.p256), name: "Pocket")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\(Self.p256)\n".utf8))
        try handle.close()
        await settings.refresh()

        await settings.remove(try #require(settings.phones.first))

        #expect(settings.note?.hasSuffix("on a line agterm did not write, so it can still log in.") == true)
    }

    @Test func anInviteWhoseSshdReadsAnotherKeysFileIsRefused() async {
        guard case .refused(let reason) = await settings().invite(address: "mac.local", port: 2222, through: settings().system) else {
            Issue.record("expected a refusal")
            return
        }
        #expect(reason.hasPrefix("sshd reads AuthorizedKeysFile .ssh/phones for me"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func noListenerIsReportedWithoutAnyHostKeyFiles() async throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("keys"))
        let settings = settings(listening: false)
        await settings.refresh()
        #expect(settings.unanswered == .init(address: "127.0.0.1", port: 22))
    }

    @Test func noListenerIsReportedWithItsPortAndNothingIsChanged() async {
        let settings = settings(listening: false)
        await settings.refresh()
        #expect(settings.unanswered == .init(address: "127.0.0.1", port: 22))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("home/.ssh").path))
    }

    @Test func aNonStandardSshdIsProbedWhereTheSheetStartsAndAnInvalidChoiceStopsTheProbe() async throws {
        let program = root.appendingPathComponent("sshd").path
        FileManager.default.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755])
        let scanned = ScanLog()
        let identity = HostIdentity(user: "me", home: root.appendingPathComponent("home").path,
                                    keyDirectory: root.appendingPathComponent("keys").path) { argv in
            switch argv[0] {
            case program: return .init(status: 0, stdout: Data("port 2200\nauthorizedkeysfile .ssh/authorized_keys\npermittunnel no\n".utf8))
            case "ssh-keyscan":
                scanned.add(argv.suffix(3).joined(separator: " "))
                return .init(status: 0, stdout: Data())
            default: return nil
            }
        }
        let settings = PhonesSettings(store: AuthorizedPhones(file: file), identity: identity, redeemer: nil, invites: LiveInvites())
        let start = try #require(identity.addresses().first)

        settings.select(PairingSshd(enabled: true, program: program))
        #expect(scanned.lines.isEmpty)
        await settings.refresh()

        #expect(settings.unanswered == .init(address: start, port: 2200))
        #expect(scanned.lines == ["-p 2200 \(start)"])
        #expect(await settings.endpointChoices(for: try #require(settings.pairing())).port == 2200)
        settings.select(PairingSshd(enabled: true, program: program, port: "2300"))
        #expect(await settings.endpointChoices(for: try #require(settings.pairing())).port == 2300)

        settings.select(PairingSshd(enabled: true, program: program, port: "0"))

        #expect(settings.setupProblem == "the port must be 1 to 65535")
        #expect(settings.unanswered == nil)
        await settings.refresh()
        #expect(scanned.lines.count == 1)
        #expect(settings.pairing() == nil)
    }

    @Test func addPhoneChecksThePolicyOfTheChosenConfig() async throws {
        let program = root.appendingPathComponent("sshd").path
        let config = root.appendingPathComponent("sshd_config").path
        FileManager.default.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: config, contents: Data())
        let queried = ScanLog()
        let identity = HostIdentity(user: "me", home: root.appendingPathComponent("home").path,
                                    keyDirectory: root.appendingPathComponent("keys").path) { argv in
            switch argv[0] {
            case program:
                queried.add(argv.prefix(3).joined(separator: " "))
                let forced = argv.prefix(3) == [program, "-f", config] ? "forcecommand /usr/libexec/sftp-server\n" : ""
                return .init(status: 0, stdout: Data("port 2200\nauthorizedkeysfile .ssh/authorized_keys\npermittunnel no\n\(forced)".utf8))
            case "ssh-keyscan": return .init(status: 0, stdout: Data("host \(Self.hostKey)\n".utf8))
            case "ssh-keygen": return .init(status: 0, stdout: Data("256 SHA256:hostfp root@host (ED25519)\n".utf8))
            default: return nil
            }
        }
        let settings = PhonesSettings(store: AuthorizedPhones(file: file), identity: identity, redeemer: "/opt/agterm/agtermctl",
                                      invites: LiveInvites())
        settings.select(PairingSshd(enabled: true, program: program, config: config))
        let model = AddPhoneModel(settings: settings, identity: try #require(settings.pairing()).identity, poll: .milliseconds(10))

        await model.show(address: "mac.local", port: 2200)

        guard case .refused(let reason) = model.step else {
            Issue.record("expected a refusal, got \(model.step)")
            return
        }
        #expect(reason.contains("ForceCommand /usr/libexec/sftp-server"))
        #expect(!queried.lines.isEmpty)
        #expect(queried.lines.allSatisfy { $0 == "\(program) -f \(config)" })
    }

    @Test func addPhoneRefusesAProgramThatWentAwayAfterTheTabChecked() async throws {
        let program = root.appendingPathComponent("sshd").path
        FileManager.default.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755])
        let settings = settings(listening: false)
        settings.select(PairingSshd(enabled: true, program: program, port: "2222"))
        #expect(settings.setupProblem == nil)

        try FileManager.default.removeItem(atPath: program)

        #expect(settings.pairing() == nil)
        #expect(settings.setupProblem == "\(program) is not an executable file")
    }

    @Test func aProbeStillRunningWhenTheChoiceChangesIsDropped() async throws {
        let gate = ProbeGate()
        let identity = HostIdentity(user: "me", home: root.appendingPathComponent("home").path,
                                    keyDirectory: root.appendingPathComponent("keys").path) { argv in
            switch argv[0] {
            case "sshd": return .init(status: 0, stdout: Data("port 22\nauthorizedkeysfile .ssh/authorized_keys\npermittunnel no\n".utf8))
            case "ssh-keyscan":
                gate.pass()
                return .init(status: 0, stdout: Data())
            default: return nil
            }
        }
        let settings = PhonesSettings(store: AuthorizedPhones(file: file), identity: identity, redeemer: nil, invites: LiveInvites())
        let probing = Task { await settings.refresh() }
        #expect(await eventually { gate.isHolding })

        settings.select(PairingSshd(enabled: true, program: "relative"))
        gate.open()
        await probing.value

        #expect(settings.unanswered == nil)
    }

    @Test func choosingAnotherSshdDropsTheLastUnansweredEndpoint() async {
        let settings = settings(listening: false)
        await settings.refresh()
        #expect(settings.unanswered == .init(address: "127.0.0.1", port: 22))

        settings.select(PairingSshd(enabled: true, program: "relative"))

        #expect(settings.unanswered == nil)
        #expect(settings.setupProblem == "the sshd must be an absolute path")
    }

    @Test func thePairedDayShowsAsADateWithoutShiftingDays() {
        #expect(PhonesSettingsView.pairedText("2026-12-01").contains("2026"))
        #expect(PhonesSettingsView.pairedText("2026-12-01").contains("1"))
        #expect(PhonesSettingsView.pairedText("not-a-day") == "not-a-day")
    }

    @Test func theSheetShowsTheCodeAndThenThePhoneThatUsedIt() async throws {
        let settings = settings()
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let showing = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })
        guard case .issued(let code, let invite) = model.step else { return }
        #expect(code.inviteSeed != nil)

        _ = try settings.store.redeem(invite.id, key: try PhoneKey.parse(Self.p256), name: "Pocket")

        #expect(await eventually { model.step == .added("Pocket") })
        await showing.value
        #expect(settings.phones.map(\.name) == ["Pocket"])
    }

    @Test func aCopiedCodeIsMarkedConcealedSoClipboardHistoryKeepsNoCopy() {
        let pasteboard = NSPasteboard(name: .init("phones-copy-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let code = PairingCode(host: "mac.local", user: "me", fingerprints: ["SHA256:abc"], inviteSeed: Data(repeating: 7, count: 32))

        code.copy(to: pasteboard)

        #expect(pasteboard.string(forType: .string) == code.url)
        #expect(pasteboard.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true)
    }

    @Test func aCodeRemovedElsewhereEndsWithoutClaimingAPhone() async throws {
        let settings = settings()
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let showing = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })
        guard case .issued(_, let invite) = model.step else { return }

        _ = try settings.store.removeInvite(invite.id)

        #expect(await eventually { model.step == .closed })
        await model.close()
        await showing.value
    }

    @Test func anExpiredCodeIsRemoved() async throws {
        let settings = settings()
        var clock = Date()
        let model = AddPhoneModel(settings: settings, identity: settings.system, now: { clock }, poll: .milliseconds(10))
        let showing = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })

        clock = clock.addingTimeInterval(PairingInvite.lifetime + 60)

        #expect(await eventually { model.step == .expired && inviteRows == 0 })
        await model.close()
        await showing.value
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

    @Test func closingWhileTheCodeIsIssuedRemovesIt() async throws {
        let gate = ProbeGate()
        let settings = settings(gate: gate)
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let showing = Task { await model.show(address: Self.held, port: 22) }
        #expect(await eventually { gate.isHolding })

        await model.close()
        gate.open()
        await showing.value

        #expect(model.step == .preparing)
        #expect(inviteRows == 0)
    }

    @Test func aPreviousCodeThatCannotBeRemovedStopsTheNextOne() async throws {
        let settings = settings()
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let first = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })
        let directory = file.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }

        await model.show(address: "127.0.0.1", port: 22)
        await model.close()
        await first.value

        guard case .refused(let reason) = model.step else {
            Issue.record("expected a refusal, got \(model.step)")
            return
        }
        #expect(reason.hasPrefix("a pairing code could not be removed"))
        #expect(inviteRows == 1)
    }

    @Test func quittingWithTheSheetOpenRevokesItsCode() async throws {
        let settings = settings()
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let showing = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })
        guard case .issued(_, let invite) = model.step else { return }
        #expect(settings.invites.ids == [invite.id])

        settings.invites.revokeAll()

        #expect(inviteRows == 0)
        #expect(settings.invites.ids.isEmpty)
        #expect(await eventually { model.step == .closed })
        await showing.value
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

    @Test func aCodeThatEndsLeavesNothingToRevoke() async throws {
        let settings = settings()
        let model = AddPhoneModel(settings: settings, identity: settings.system, poll: .milliseconds(10))
        let showing = Task { await model.show(address: "mac.local", port: 22) }
        #expect(await eventually { if case .issued = model.step { true } else { false } })
        guard case .issued(_, let invite) = model.step else { return }

        _ = try settings.store.redeem(invite.id, key: try PhoneKey.parse(Self.p256), name: "Pocket")

        #expect(await eventually { model.step == .added("Pocket") })
        await showing.value
        #expect(settings.invites.ids.isEmpty)
        await model.close()
        #expect(settings.invites.ids.isEmpty)
    }
}
