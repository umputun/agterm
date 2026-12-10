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
                return .init(status: 255, stdout: Data())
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

    private func remove(_ target: String) throws -> [String] {
        var lines: [String] = []
        try Phone.Remove.parse([target]).execute(phones: phones, output: { lines.append($0) })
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

    @Test func ctrlCAtThePromptRemovesTheRequest() throws {
        var cleanup: (@Sendable () -> Void)?
        var removed = false
        _ = try pair(interrupted: { cleanup = $0 }, answer: { _ in
            cleanup?()
            removed = !keysText.contains("agterm-confirm") && !keysText.contains("agterm-pairing")
            return nil
        }, duringWait: { clock in
            ask(try? inviteID(), name: "Pocket", at: clock)
        })
        #expect(removed)
        #expect(try phones.list().isEmpty)
    }

    @Test(arguments: [("y\n", "y"), (" Yes \n", " Yes "), ("y", nil), ("", nil), ("y" + String(repeating: " ", count: 80) + "x\n", nil)])
    func theAnswerIsOnlyAWholeLineWithinTheLimit(_ typed: String, _ expected: String?) throws {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        defer { close(ends[0]) }
        _ = typed.withCString { write(ends[1], $0, strlen($0)) }
        close(ends[1])
        #expect(Phone.Pair.readAnswer(from: ends[0], until: Date().addingTimeInterval(5)) == expected)
    }

    @Test func noAnswerByTheDeadlineIsNoAnswer() {
        var ends: [Int32] = [0, 0]
        #expect(pipe(&ends) == 0)
        defer {
            close(ends[0])
            close(ends[1])
        }
        #expect(Phone.Pair.readAnswer(from: ends[0], until: Date().addingTimeInterval(0.2)) == nil)
    }

    @Test func pairNeedsATerminalToConfirmThePhone() {
        let failure = refusal { _ = try pair(terminal: false) { _ in } }
        #expect(failure == "phone pair asks you to confirm the phone, so it needs a terminal")
        #expect(!FileManager.default.fileExists(atPath: phones.file.path))
    }

    @Test func showCodePrintsTheCodeWithItsInviteKey() throws {
        let lines = try pair(["--show-code"]) { clock in
            clock = clock.addingTimeInterval(60)
            ask(try? inviteID(), name: "P", at: clock)
        }
            .filter { $0.hasPrefix("agterm://") }
        #expect(lines.count == 1)
        let code = try #require(PairingCode(url: lines[0]))
        #expect(code.host == "mac.ts.net" && code.port == 2222 && code.user == "me")
        #expect(code.inviteSeed?.base64EncodedString() == "LQa4oAPPC14bwfu6I8L1TmTMyl1/etzP/ES++SbV1sQ=")
        #expect(code.confirm)
    }

    @Test func anUnusedCodeIsRemovedWhenItExpires() throws {
        var waits = 0
        let failure = refusal {
            _ = try pair { clock in
                waits += 1
                clock = clock.addingTimeInterval(100)
            }
        }
        #expect(failure == "the pairing code expired; run agtermctl phone pair again")
        #expect(waits == 3)
        #expect(!String(decoding: try Data(contentsOf: phones.file), as: UTF8.self).contains("agterm-pairing"))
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
        let silent = refusal { _ = try pair(identity: identity(listening: false)) { _ in } }
        #expect(silent?.hasPrefix("no pairing code: ") == true)
        #expect(!FileManager.default.fileExists(atPath: phones.file.path))
    }

    @Test func terminalQRIsSquareWithAQuietBorder() throws {
        let lines = try #require(Phone.Pair.terminalQR("agterm://host?h=a&u=b&fp=SHA256%3Ax"))
        let rows = lines.map { $0.replacingOccurrences(of: "\u{1B}[30;47m", with: "").replacingOccurrences(of: "\u{1B}[0m", with: "") }
        let width = try #require(rows.first?.count)
        #expect(rows.allSatisfy { $0.count == width })
        #expect(rows.count == (width + 1) / 2)
        #expect(rows.prefix(2).allSatisfy { $0.allSatisfy { $0 == " " } })
        #expect(rows.suffix(2).allSatisfy { $0.allSatisfy { $0 == " " } })
        #expect(Phone.Pair.terminalQR(String(repeating: "x", count: 5000)) == nil)
    }

    @Test func aPhoneAlreadyAddedUsesTheCodeAndPairAddsNothing() throws {
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "Pocket")
        let lines = try pair(answer: { _ in "y" }, duringWait: { clock in
            clock = clock.addingTimeInterval(60)
            ask(try? inviteID(), name: "Again", at: clock)
        })
        #expect(lines.last == "the code ended without adding a phone")
        #expect(try phones.list().map(\.name) == ["Pocket"])
    }

    @Test func aRedeemJustBeforeTheDeadlineCountsWhenTheWaitWakesAfterIt() throws {
        let lines = try pair(answer: { _ in "y" }, duringWait: { clock in
            clock = clock.addingTimeInterval(PairingInvite.lifetime - 1)
            ask(try? inviteID(), name: "Late", at: clock)
            clock = clock.addingTimeInterval(1)
        })
        #expect(lines.last == "added Late")
    }

    @Test func redeemPrintsThePhoneItAdded() throws {
        let invite = PairingInvite(id: UUID(), seed: Data(count: 32), publicKey: "AAAAC3NzaC1lZDI1NTE5AAAAIDqzJaizPyIEuWSayJWZD6LFeesKbQXDdLlMfySgsrZC",
                                   expires: Self.start.addingTimeInterval(300))
        try phones.addInvite(invite, redeemer: Self.redeemer, now: Self.start)
        let output = try redeem(invite.id.uuidString, input: #"{"key": "\#(Self.p256)", "name": "Pocket"}"#)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(output.joined().utf8)) as? [String: Any])
        #expect(object["added"] as? Bool == true)
        #expect((object["phone"] as? [String: Any])?["id"] as? String == invite.id.uuidString.lowercased())
        #expect(refusal { _ = try redeem(invite.id.uuidString, input: #"{"key": "\#(Self.p256b)", "name": "x"}"#) }
            == AuthorizedPhones.Failure.noInvite.message)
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

    @Test func redeemReportsADeclineAndFails() throws {
        let id = try confirmInvite()
        let (lines, exit) = redeemWaiting(id) { _ = try? phones.decline(id) }
        #expect(exit == 1)
        #expect(lines.last?["confirmed"] as? Bool == false)
        #expect(try phones.list().isEmpty)
    }

    @Test func redeemDeclinesARequestNobodyAnswersBeforeItsDeadline() throws {
        let id = try confirmInvite()
        var clock = Self.start
        var pauses = 0
        let (lines, exit) = redeemWaiting(id, now: { clock }, pause: {
            pauses += 1
            clock = clock.addingTimeInterval(30)
        })
        #expect(exit == 1)
        #expect(pauses == 5)
        #expect(lines.last?["confirmed"] as? Bool == false)
        #expect(!keysText.contains("agterm-confirm"))
    }

    @Test func aKeyAgtermAddsWhileTheRequestWaitsCountsAsAdded() throws {
        let id = try confirmInvite()
        let (lines, exit) = redeemWaiting(id) {
            _ = try? phones.add(try PhoneKey.parse(Self.p256), name: "Other")
            _ = try? phones.confirm(id, now: { Self.start })
        }
        #expect(exit == nil)
        #expect(lines.last?["added"] as? Bool == false)
        #expect((lines.last?["phone"] as? [String: Any])?["name"] as? String == "Other")
    }

    @Test(arguments: [("not-a-uuid", #"{"key": "k", "name": "n"}"#, "not an invite id: not-a-uuid"),
                      ("11111111-2222-3333-4444-555555555555", "{", #"expected {"key": ..., "name": ...} on stdin"#)])
    func redeemRefusesABadIdOrRequest(_ id: String, _ input: String, _ message: String) {
        #expect(refusal { _ = try redeem(id, input: input) } == message)
    }

    @Test func redeemRefusesARequestOverTheLimit() {
        let padded = #"{"key": "\#(Self.p256)", "name": "n"}"# + String(repeating: " ", count: Phone.Redeem.inputLimit)
        #expect(refusal { _ = try redeem(UUID().uuidString, input: padded) } == "the request is over 8192 bytes")
    }

    @Test func listShowsNamesPairedDatesAndIds() throws {
        #expect(try list() == ["no phones"])
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "A")
        _ = try phones.add(try PhoneKey.parse(Self.p256b), name: "B")
        let phones = try phones.list()
        #expect(try list() == phones.map { "\($0.name)  paired \($0.paired)  \($0.id.uuidString.lowercased())" })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(try list(["--json"]).joined().utf8)) as? [[String: Any]])
        #expect(json.map { $0["name"] as? String } == ["A", "B"])
        #expect(json.map { $0["push"] as? Bool } == [false, false])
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

    @Test func aPlainListDoesNotReadThePushBook() throws {
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "A")
        try FileManager.default.createDirectory(at: book.file, withIntermediateDirectories: true)
        #expect(try list().count == 1)
        #expect(refusal { _ = try list(["--json"]) } == "cannot read \(book.file.path)")
    }

    @Test func pushRefusesAnUnpairedKeyAMalformedRegistrationAndAnOversizedOne() throws {
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "A")
        #expect(refusal { _ = try push(["--key", Self.p256b], input: "reg") } == "no paired phone has this key")
        #expect(refusal { _ = try push(["--key", Self.p256], input: "not a registration") } == "the registration is not a relay registration")
        #expect(refusal { _ = try push(["--key", Self.p256], input: "") } == "the registration is not a relay registration")
        #expect(refusal { _ = try push(["--key", Self.p256], input: String(repeating: "a", count: Phone.Push.inputLimit + 1)) }
            == "the registration is over 4096 bytes")
        #expect(refusal { _ = try push(["--key", "ssh-ed25519 AAAA"], input: "reg") } != nil)
        #expect(try book.entries().isEmpty)
    }

    @Test func removeTakesAnIdOrAUniqueNameAndRefusesAnAmbiguousOne() throws {
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "Twin")
        _ = try phones.add(try PhoneKey.parse(Self.p256b), name: "Twin")
        let ids = try phones.list().map { $0.id.uuidString.lowercased() }
        #expect(refusal { _ = try remove("Twin") } == "several phones are named Twin; remove one by id: \(ids.joined(separator: ", "))")
        #expect(refusal { _ = try remove("Nobody") } == "no phone Nobody")
        #expect(try remove(ids[0].uppercased()) == ["removed Twin"])
        #expect(try remove("Twin") == ["removed Twin"])
        #expect(try phones.list().isEmpty)
    }

    @Test func removeWarnsWhenTheKeyStaysOnAForeignLine() throws {
        _ = try phones.add(try PhoneKey.parse(Self.p256), name: "Pocket")
        let file = home.appendingPathComponent(".ssh/authorized_keys")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\(Self.p256)\n".utf8))
        try handle.close()
        #expect(try remove("Pocket") == ["removed Pocket",
                                          "its key is still in \(file.path) on a line agterm did not write, so it can still log in"])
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

    @Test func pairWithOnlyAConfigChecksThatConfigThroughTheDefaultSshd() throws {
        let config = keys.appendingPathComponent("sshd_config").path
        FileManager.default.createFile(atPath: config, contents: Data())
        let custom = identity(forceCommand: "/usr/libexec/sftp-server")
        let system = identity()
        let queried = Locked([String]())
        let host = HostIdentity(user: "me", home: home.path, keyDirectory: keys.path) { argv in
            guard argv[0].hasSuffix("sshd") else { return system.run(argv) }
            queried.withLock { $0.append(argv.prefix(3).joined(separator: " ")) }
            return argv.dropFirst().first == "-f" ? custom.run(["sshd"] + argv.dropFirst(3)) : system.run(argv)
        }
        let forced = refusal { _ = try pair(["--sshd-config", config], identity: host) { _ in } }
        #expect(forced == "no pairing code: sshd runs ForceCommand /usr/libexec/sftp-server for me, which would replace the pairing login's own command")
        #expect(!queried.withLock { $0 }.isEmpty)
        #expect(queried.withLock { $0 }.allSatisfy { $0 == "sshd -f \(config)" })
    }

    @Test(arguments: [["--sshd", "sshd"], ["--sshd", "/nonexistent/sshd"], ["--sshd-config", "sshd_config"],
                      ["--sshd-config", "/nonexistent/sshd_config"]])
    func pairRefusesARelativeOrMissingSshdOrConfig(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try Phone.Pair.parse(arguments) }
    }

    @Test(arguments: [["--port", "0"], ["--port", "65536"], ["a"], ["--address", "-oProxyCommand=x"], ["--address", "a,b"]])
    func pairRefusesABadPortAddressOrExtraArguments(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try Phone.Pair.parse(arguments) }
    }

    @Test func phoneIsNotAControlCommand() throws {
        #expect(!(try Agtermctl.parseAsRoot(["phone", "list"]) is any RequestCommand))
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
