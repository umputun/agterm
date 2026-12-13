import ArgumentParser
import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct PhoneCommandsTests {
    static let p256 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
    static let p256b = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ= agterm-phone"
    static let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El"
    static let inviteKey = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    QyNTUxOQAAACA6syWosz8iBLlkmsiVmQ+ixXnrCm0Fw3S5TH8koLK2QgAAAIjIhbFIyIWx
    SAAAAAtzc2gtZWQyNTUxOQAAACA6syWosz8iBLlkmsiVmQ+ixXnrCm0Fw3S5TH8koLK2Qg
    AAAEAtBrigA88LXhvB+7ojwvVOZMzKXX963M/8RL75JtXWxDqzJaizPyIEuWSayJWZD6LF
    eesKbQXDdLlMfySgsrZCAAAAAAECAwQF
    -----END OPENSSH PRIVATE KEY-----

    """
    static let redeemer = "/opt/agterm/agtermctl"
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    let home: URL
    let keys: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phone-cli-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        keys = root.appendingPathComponent("etc-ssh")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try Data("\(Self.hostKey) root@host\n".utf8).write(to: keys.appendingPathComponent("ssh_host_ed25519_key.pub"))
    }

    private var phones: AuthorizedPhones { AuthorizedPhones(file: home.appendingPathComponent(".ssh/authorized_keys")) }
    private var book: PhonePushBook { PhonePushBook(file: home.appendingPathComponent("state/phone-push.json")) }

    private func identity(keysFile: String = ".ssh/authorized_keys", forceCommand: String = "none", tunnel: String = "no",
                          listening: Bool = true, matching: Bool = true) -> HostIdentity {
        HostIdentity(user: "me", home: home.path, keyDirectory: keys.path) { argv in
            switch argv[0] {
            case "sshd" where argv.contains("-C") && !matching:
                return .init(status: 255, stdout: Data(), stderr: Data("""
                    /etc/ssh/sshd_config line 9: Deprecated option UsePrivilegeSeparation
                    /etc/ssh/sshd_config.d/50-cloud-init.conf: Permission denied
                    usage: sshd [-46DdeGiqTtV]

                    """.utf8))
            case "sshd":
                let text = "port 2222\nauthorizedkeysfile \(keysFile)\nforcecommand \(forceCommand)\npermittunnel \(tunnel)\n"
                return .init(status: 0, stdout: Data(text.utf8))
            case "ssh-keyscan": return .init(status: 0, stdout: Data((listening ? "host \(Self.hostKey)\n" : "").utf8))
            case "ssh-keygen" where argv.contains("-t"):
                try? Data(Self.inviteKey.utf8).write(to: URL(fileURLWithPath: argv[argv.count - 1]))
                return .init(status: 0, stdout: Data())
            case "ssh-keygen": return .init(status: 0, stdout: Data("256 SHA256:v94tXtStsbw2dnShQc8XCBdfVUmaDNoJd/P2njZQCSM root@host (ED25519)\n".utf8))
            case "tailscale": return .init(status: 0, stdout: Data(#"{"Self":{"DNSName":"mac.ts.net."}}"#.utf8))
            default: return nil
            }
        }
    }

    private func pair(_ arguments: [String] = [], identity: HostIdentity? = nil, terminal: Bool = true,
                      interrupted: @escaping (@escaping @Sendable () -> Void) -> Void = { _ in },
                      answer: @escaping (Date) -> String? = { _ in nil },
                      duringWait: @escaping (inout Date) -> Void) throws -> [String] {
        var lines: [String] = []
        var clock = Self.start
        var context = Phone.Pair.Context(identity: identity ?? self.identity(), store: phones, redeemer: Self.redeemer)
        context.now = { clock }
        context.wait = { duringWait(&clock) }
        context.interrupted = interrupted
        context.isTerminal = { terminal }
        context.answer = answer
        try Phone.Pair.parse(arguments).execute(context, output: { lines.append($0) })
        return lines.joined(separator: "\n").components(separatedBy: "\n")
    }

    private func inviteID() throws -> String {
        let text = String(decoding: try Data(contentsOf: phones.file), as: UTF8.self)
        let match = try #require(text.firstMatch(of: /agterm-pairing:([0-9a-f-]{36}):/))
        return String(match.1)
    }

    private func ask(_ id: String?, key: String = Self.p256, name: String, at: Date) {
        guard let id, let invite = UUID(uuidString: id), let key = try? PhoneKey.parse(key) else { return }
        _ = try? phones.redeem(invite, key: key, name: name, now: { at }, digits: { "482913" })
    }

    private var keysText: String { (try? String(contentsOf: phones.file, encoding: .utf8)) ?? "" }

    private func redeem(_ id: String, input: String, now: @escaping () -> Date = { Self.start }) throws -> [String] {
        var lines: [String] = []
        try Phone.Redeem.parse([id]).execute(store: phones, input: Data(input.utf8), now: now, output: { lines.append($0) })
        return lines
    }

    private func list(_ arguments: [String] = []) throws -> [String] {
        var lines: [String] = []
        try Phone.List.parse(arguments).execute(phones: phones, book: book, output: { lines.append($0) })
        return lines
    }

    private func refusal(_ body: () throws -> Void) -> String? {
        do {
            try body()
            return nil
        } catch {
            return String(describing: error)
        }
    }

    @Test func ctrlCWhileWaitingRemovesTheCode() throws {
        var cleanup: (@Sendable () -> Void)?
        var installed = false
        let lines = try pair(interrupted: { cleanup = $0 }, duringWait: { _ in
            installed = (try? inviteID()) != nil
            cleanup?()
        })
        #expect(installed)
        #expect(!String(decoding: try Data(contentsOf: phones.file), as: UTF8.self).contains("agterm-pairing"))
        #expect(lines.last == "the code ended without adding a phone")
    }

    @Test func pairAddsThePhoneOnlyOnceTheHostConfirmsIt() throws {
        var deadline: Date?
        let lines = try pair(answer: { deadline = $0; return " Y " }, duringWait: { clock in
            clock = clock.addingTimeInterval(60)
            ask(try? inviteID(), name: "Pocket", at: clock)
        })
        #expect(lines.first?.hasPrefix("\u{1B}[30;47m") == true)
        #expect(lines.contains("It connects to mac.ts.net port 2222 as me."))
        #expect(!lines.contains { $0.hasPrefix("agterm://") })
        #expect(lines.contains("Pocket asks to pair. Check that the phone shows 482 913."))
        #expect(deadline == Self.start.addingTimeInterval(60 + AuthorizedPhones.confirmWindow))
        #expect(lines.last == "added Pocket")
        #expect(try phones.list().map(\.name) == ["Pocket"])
        #expect(!keysText.contains("agterm-pairing") && !keysText.contains("agterm-confirm"))
    }

    @Test(arguments: [("n", "declined: Pocket was not added"), (nil, "no answer: Pocket was not added")])
    func aDeclinedOrUnansweredRequestAddsNothing(_ answer: String?, _ last: String) throws {
        let lines = try pair(answer: { _ in answer }, duringWait: { clock in
            clock = clock.addingTimeInterval(60)
            ask(try? inviteID(), name: "Pocket", at: clock)
        })
        #expect(lines.last == last)
        #expect(try phones.list().isEmpty)
        #expect(!keysText.contains("agterm-confirm"))
    }

    @Test func pairRefusesAForceCommandOrAKeysFileSshdDoesNotRead() {
        let forced = refusal { _ = try pair(identity: identity(forceCommand: "/usr/libexec/sftp-server")) { _ in } }
        #expect(forced == "no pairing code: sshd runs ForceCommand /usr/libexec/sftp-server for me, which would replace the pairing login's own command")
        let elsewhere = refusal { _ = try pair(identity: identity(keysFile: "/etc/ssh/keys/%u")) { _ in } }
        #expect(elsewhere?.hasPrefix("no pairing code: sshd reads AuthorizedKeysFile /etc/ssh/keys/%u for me") == true)
        let tunnel = refusal { _ = try pair(identity: identity(tunnel: "yes")) { _ in } }
        #expect(tunnel == "no pairing code: sshd allows tunnel forwarding (PermitTunnel) for me, which the pairing login could use")
        let unknown = refusal { _ = try pair(identity: identity(matching: false)) { _ in } }
        #expect(unknown?.hasPrefix("no pairing code: sshd did not report me's settings for port 2222") == true)
        #expect(unknown?.hasSuffix("/etc/ssh/sshd_config line 9: Deprecated option UsePrivilegeSeparation; "
            + "/etc/ssh/sshd_config.d/50-cloud-init.conf: Permission denied") == true)
        let silent = refusal { _ = try pair(identity: identity(listening: false)) { _ in } }
        #expect(silent?.hasPrefix("no pairing code: ") == true)
        #expect(!FileManager.default.fileExists(atPath: phones.file.path))
    }

    private func confirmInvite() throws -> UUID {
        let invite = PairingInvite(id: UUID(), seed: Data(count: 32), publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIDqzJaizPyIEuWSayJWZD6LFeesKbQXDdLlMfySgsrZC",
                                   expires: Self.start.addingTimeInterval(300))
        try phones.addInvite(invite, redeemer: Self.redeemer, confirm: true, now: Self.start)
        return invite.id
    }

    private func redeemWaiting(_ id: UUID, now: @escaping () -> Date = { Self.start },
                               pause: @escaping () -> Void) -> (lines: [[String: Any]], exit: Int32?) {
        var lines: [[String: Any]] = []
        do {
            try Phone.Redeem.parse([id.uuidString]).execute(
                store: phones, input: Data(#"{"key": "\#(Self.p256)", "name": "Pocket"}"#.utf8), now: now, pause: pause,
                output: { lines.append((try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) ?? [:]) })
            return (lines, nil)
        } catch {
            return (lines, (error as? ExitCode)?.rawValue ?? -1)
        }
    }

    @Test func redeemPrintsTheDigitsThenThePhoneTheHostConfirmed() throws {
        let id = try confirmInvite()
        let (lines, exit) = redeemWaiting(id) { _ = try? phones.confirm(id, now: { Self.start }) }
        #expect(exit == nil)
        #expect(lines.count == 2)
        #expect((lines.first?["confirm"] as? String)?.count == 6)
        #expect(lines.first?["expires"] as? Int == Int(Self.start.timeIntervalSince1970 + AuthorizedPhones.confirmWindow))
        #expect(lines.last?["added"] as? Bool == true)
        #expect((lines.last?["phone"] as? [String: Any])?["id"] as? String == id.uuidString.lowercased())
    }

    private func push(_ arguments: [String], input: String = "") throws -> [String] {
        var lines: [String] = []
        try Phone.Push.parse(arguments).execute(phones: phones, book: book, input: Data(input.utf8), output: { lines.append($0) })
        return lines
    }

    private func pushFlags() throws -> [Bool?] {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(try list(["--json"]).joined().utf8)) as? [[String: Any]])
        return json.map { $0["push"] as? Bool }
    }

    @Test func pushFilesAPairedPhonesRegistrationAndClearDropsIt() throws {
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "A")
        _ = try phones.add(try PhoneKey.parse(Self.p256b), name: "B")
        #expect(try push(["--key", Self.p256], input: "c2VhbGVk-reg_1\n") == [#"{"push":true}"#])
        #expect(try pushFlags() == [true, false])
        #expect(try book.entries() == [try PhoneKey.parse(Self.p256).base64: "c2VhbGVk-reg_1"])
        #expect(try push(["--key", Self.p256], input: "c2VhbGVk-reg_2") == [#"{"push":true}"#])
        #expect(try book.entries().values.sorted() == ["c2VhbGVk-reg_2"])
        #expect(try push(["--key", Self.p256, "--clear"]) == [#"{"push":false}"#])
        #expect(try pushFlags() == [false, false])
    }

    @Test func pairChecksThePolicyOfTheNamedSshdAndConfig() throws {
        let program = keys.appendingPathComponent("sshd").path
        let config = keys.appendingPathComponent("sshd_config").path
        FileManager.default.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: config, contents: Data())
        let custom = identity(forceCommand: "/usr/libexec/sftp-server")
        let system = identity()
        let queried = Locked([String]())
        let host = HostIdentity(user: "me", home: home.path, keyDirectory: keys.path) { argv in
            guard argv[0].hasSuffix("sshd") else { return system.run(argv) }
            queried.withLock { $0.append(argv.prefix(3).joined(separator: " ")) }
            return argv[0] == program ? custom.run(["sshd"] + argv.dropFirst(3)) : system.run(argv)
        }
        let forced = refusal { _ = try pair(["--sshd", program, "--sshd-config", config], identity: host) { _ in } }
        #expect(forced == "no pairing code: sshd runs ForceCommand /usr/libexec/sftp-server for me, which would replace the pairing login's own command")
        #expect(!queried.withLock { $0 }.isEmpty)
        #expect(queried.withLock { $0 }.allSatisfy { $0 == "\(program) -f \(config)" })
    }
}

extension AuthorizedPhones {
    func add(_ key: PhoneKey, name: String, now: Date = Date()) throws -> Addition {
        let invite = PairingInvite(id: UUID(), seed: Data(repeating: 1, count: 32),
                                   publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El",
                                   expires: now.addingTimeInterval(PairingInvite.lifetime))
        try addInvite(invite, redeemer: PhoneCommandsTests.redeemer, now: now)
        return try redeem(invite.id, key: key, name: name, now: { now })
    }
}
