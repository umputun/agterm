import Foundation
import Testing
@testable import agtermCore

@Suite struct AuthorizedPhonesTests {
    static let blob1 = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
    static let blob2 = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ="
    static let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El x"
    static let p384 = "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBB/njT3kj5m35+vJA7hH6ZFIlYRfw0UfZuEVIMkRH2cOR"
        + "NUP8zlcr9hoZstjIXHcZevbkngyXRlrr0etOY+1kRjRixCPb6NHYwFBUzsGUiQgacX7G6k+nhO1Gxqerhtidw== x"
    static let day = Date(timeIntervalSince1970: 1_796_131_200)

    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phones-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private var file: URL { root.appendingPathComponent("home/.ssh/authorized_keys") }

    private func key(_ blob: String, comment: String = "agterm-phone") throws -> PhoneKey {
        try PhoneKey.parse("ecdsa-sha2-nistp256 \(blob) \(comment)")
    }

    private func write(_ text: String, mode: Int = 0o600) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    private func contents() throws -> String { String(decoding: try Data(contentsOf: file), as: UTF8.self) }

    private func mode(_ path: String) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func added(_ result: AuthorizedPhones.Addition) throws -> AuthorizedPhone {
        guard case .added(let phone) = result else {
            Issue.record("expected an added phone, got \(result)")
            throw CancellationError()
        }
        return phone
    }

    @Test(arguments: [
        ("ecdsa-sha2-nistp256 \(blob1)", nil),
        ("  ecdsa-sha2-nistp256 \(blob1) a comment  ", PhoneKey.Refusal.notOneKey),
        ("restrict ecdsa-sha2-nistp256 \(blob1) c", .notOneKey),
        ("command=\"x\" ecdsa-sha2-nistp256 \(blob1)", .unsupportedType("command=\"x\"")),
        (ed25519, .unsupportedType("ssh-ed25519")),
        (p384, .unsupportedType("ecdsa-sha2-nistp384")),
        ("ecdsa-sha2-nistp256 \(blob1)\necdsa-sha2-nistp256 \(blob2)", .notOneLine),
        ("ecdsa-sha2-nistp256 \(blob1)\u{1b}[31m", .notOneLine),
        ("ecdsa-sha2-nistp256 notbase64!!", .malformed),
        ("ecdsa-sha2-nistp256 \(String(ed25519.split(separator: " ")[1]))", .malformed),
        ("ecdsa-sha2-nistp256", .notOneKey),
        ("ecdsa-sha2-nistp256 \(blob1) \u{0301}x", nil),
    ] as [(String, PhoneKey.Refusal?)])
    func aPastedKeyIsOneP256KeyOrRefused(pasted: String, refusal: PhoneKey.Refusal?) {
        do {
            _ = try PhoneKey.parse(pasted)
            #expect(refusal == nil)
        } catch let error as PhoneKey.Refusal {
            #expect(error == refusal)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func addCreatesTheDirectoryAndFileWithPrivateModesAndOneRestrictedLine() throws {
        let phones = AuthorizedPhones(file: file)
        let phone = try added(try phones.add(try key(Self.blob1), name: "Eugene's iPhone", now: Self.day))

        #expect(try mode(file.deletingLastPathComponent().path) == 0o700)
        #expect(try mode(file.path) == 0o600)
        #expect(phone.name == "EugenesiPhone")
        #expect(try contents() == "\(AuthorizedPhones.options) ecdsa-sha2-nistp256 \(Self.blob1) agterm-phone:\(phone.id.uuidString.lowercased()):\(phone.paired):EugenesiPhone\n")
        #expect(try phones.list() == [phone])
        #expect(phone.paired.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil)
    }

    @Test func otherLinesKeepEveryByteAndModeIncludingCRLFAndInvalidUTF8() throws {
        var original = Data("# keys\r\nssh-ed25519 AAAA x\r\n".utf8)
        original.append(contentsOf: [0xFF, 0xFE, 0x0A])
        original.append(Data("command=\"echo a b\" \(Self.ed25519)".utf8))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: file.path)
        let phones = AuthorizedPhones(file: file)

        let phone = try added(try phones.add(try key(Self.blob1), name: "phone", now: Self.day))
        let after = try Data(contentsOf: file)

        var expected = original
        expected.append(0x0A)
        expected.append(Data("\(AuthorizedPhones.options) ecdsa-sha2-nistp256 \(Self.blob1) \(AuthorizedPhones.comment(phone))\n".utf8))
        #expect(after == expected)
        #expect(try mode(file.path) == 0o400)

        _ = try phones.remove(phone.id)
        var restored = original
        restored.append(0x0A)
        #expect(try Data(contentsOf: file) == restored)
    }

    @Test(arguments: [true, false])
    func aKeyAlsoOnAForeignLineIsRefusedInEitherOrder(foreignFirst: Bool) throws {
        let foreign = "from=\"10.0.0.1\" ecdsa-sha2-nistp256 \(Self.blob1) mine\n"
        let phones = AuthorizedPhones(file: file)
        if foreignFirst {
            try write(foreign)
        } else {
            _ = try added(try phones.add(try key(Self.blob1), name: "phone"))
            try write(try contents() + foreign)
        }
        let before = try contents()
        #expect(throws: AuthorizedPhones.Failure.keyAddedElsewhere) { try phones.add(try key(Self.blob1), name: "phone") }
        #expect(try contents() == before)
    }

    @Test func removingAnEntryWhoseKeyAlsoSitsOnAForeignLineSaysSo() throws {
        let phones = AuthorizedPhones(file: file)
        let phone = try added(try phones.add(try key(Self.blob1), name: "phone"))
        try write(try contents() + "ecdsa-sha2-nistp256 \(Self.blob1) mine\n")

        let removal = try #require(try phones.remove(phone.id))

        #expect(removal.keyRemainsElsewhere)
        #expect(try contents() == "ecdsa-sha2-nistp256 \(Self.blob1) mine\n")
    }

    @Test(arguments: [
        "restrict,pty ecdsa-sha2-nistp256 \(blob2) agterm-phone:not-a-uuid:2026-12-01:x",
        "restrict,pty,port-forwarding ecdsa-sha2-nistp256 \(blob2) agterm-phone:11111111-2222-3333-4444-555555555555:2026-12-01:x",
        "ecdsa-sha2-nistp256 \(blob2) agterm-phone:11111111-2222-3333-4444-555555555555:2026-12-01:x",
        "restrict,pty ecdsa-sha2-nistp256 \(blob2) agterm-phone:11111111-2222-3333-4444-555555555555:2026-12-01:x extra",
        "# restrict,pty ecdsa-sha2-nistp256 \(blob2) agterm-phone:11111111-2222-3333-4444-555555555555:2026-12-01:x",
    ])
    func aForeignLineContainingTheMarkerTextIsNeverListedOrRemoved(line: String) throws {
        try write(line + "\n")
        let phones = AuthorizedPhones(file: file)
        #expect(try phones.list().isEmpty)
        #expect(try phones.remove(try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))) == nil)
        #expect(try contents() == line + "\n")
    }

    @Test func anUpgradeRewritesOnlyTheOldPhoneLinesOptionsAndASecondFindsItCurrent() throws {
        let first = "11111111-2222-3333-4444-555555555555", second = "66666666-2222-3333-4444-555555555555"
        let before = "# keys\r\ncommand=\"echo a b\" \(Self.ed25519)\n"
            + "restrict,pty ecdsa-sha2-nistp256 \(Self.blob1) agterm-phone:\(first):2026-12-01:pocket\r\n"
            + "\(AuthorizedPhones.options) ecdsa-sha2-nistp256 \(Self.blob2) agterm-phone:\(second):2026-12-02:other"
        try write(before)
        let phones = AuthorizedPhones(file: file)

        #expect(try phones.upgrade(try key(Self.blob1)) == .changed)
        let after = before.replacingOccurrences(of: "restrict,pty ecdsa", with: "\(AuthorizedPhones.options) ecdsa")
        #expect(try contents() == after)
        #expect(try phones.upgrade(try key(Self.blob1)) == .current)
        #expect(try phones.upgrade(try key(Self.blob2)) == .current)
        #expect(try contents() == after)

        try write(before)
        #expect(try phones.list().map(\.name) == ["pocket", "other"])
        _ = try phones.remove(try #require(UUID(uuidString: first)))
        _ = try phones.remove(try #require(UUID(uuidString: second)))
        #expect(try contents() == "# keys\r\ncommand=\"echo a b\" \(Self.ed25519)\n")
    }

    @Test func aKeyOnlyOnAForeignLineIsNotUpgraded() throws {
        let phones = AuthorizedPhones(file: file)
        #expect(try phones.upgrade(try key(Self.blob1)) == nil)
        let foreign = "restrict,pty ecdsa-sha2-nistp256 \(Self.blob1) mine\n"
        try write(foreign)
        #expect(try phones.upgrade(try key(Self.blob1)) == nil)
        #expect(try contents() == foreign)
    }

    @Test func anOwnedSymlinkedFileIsEditedThroughAndStaysALink() throws {
        let target = root.appendingPathComponent("dotfiles/authorized_keys")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ssh-ed25519 AAAA x\n".utf8).write(to: target)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)

        _ = try added(try AuthorizedPhones(file: file).add(try key(Self.blob1), name: "phone"))

        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == target.path)
        #expect(String(decoding: try Data(contentsOf: target), as: UTF8.self).contains(Self.blob1))
        #expect(FileManager.default.fileExists(atPath: target.path + ".agterm-lock"))
    }

    private func invite(_ id: UUID = UUID(), expires: Date = Self.day.addingTimeInterval(300)) -> PairingInvite {
        PairingInvite(id: id, seed: Data(repeating: 1, count: 32), publicKey: PairingInviteTests.publicKey, expires: expires)
    }

    static let redeemer = "/Applications/agterm.app/Contents/MacOS/agtermctl"

    @Test func anInviteRowRunsOnlyRedeemUntilItsExpiry() throws {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let phones = AuthorizedPhones(file: file)
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        let line = try contents()
        #expect(line.hasPrefix("restrict,command=\"'\(Self.redeemer)' phone redeem 11111111-2222-3333-4444-555555555555\",expiry-time=\""))
        #expect(line.hasSuffix(" ssh-ed25519 \(PairingInviteTests.publicKey) agterm-pairing:11111111-2222-3333-4444-555555555555:\(Int(Self.day.timeIntervalSince1970) + 300)\n"))
        #expect(line.contains("expiry-time=\"\(AuthorizedPhones.expiryText(Self.day.addingTimeInterval(300)))\""))
        #expect(try phones.list().isEmpty)
    }

    @Test func anExpiredInviteRedeemsNothingAndIsSwept() throws {
        try write("ssh-ed25519 AAAA mine\n")
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        #expect(throws: AuthorizedPhones.Failure.inviteExpired) {
            try phones.redeem(id, key: try key(Self.blob1), name: "a", now: { Self.day.addingTimeInterval(300) })
        }
        #expect(try contents() == "ssh-ed25519 AAAA mine\n")
        #expect(try phones.list().isEmpty)
    }

    @Test func sshdReadsTheExpiryAsUTC() {
        #expect(AuthorizedPhones.expiryText(Date(timeIntervalSince1970: 1_800_000_000)) == "20270115080000Z")
    }

    @Test func twoRedeemsOfOneInviteAtOnceAddOnePhone() async throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        let keys = [try key(Self.blob1), try key(Self.blob2)]
        let outcomes = await withTaskGroup(of: Bool.self) { group in
            for key in keys {
                group.addTask { (try? phones.redeem(id, key: key, name: "p", now: { Self.day })) != nil }
            }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        #expect(outcomes.filter { $0 }.count == 1)
        #expect(try phones.list().count == 1)
    }

    private func pendingRequest(_ phones: AuthorizedPhones, _ id: UUID, blob: String = AuthorizedPhonesTests.blob1, at: Date = AuthorizedPhonesTests.day) throws -> PendingPhone {
        try phones.addInvite(invite(id), redeemer: Self.redeemer, confirm: true, now: Self.day)
        let result = try phones.redeem(id, key: try key(blob), name: "Pocket", now: { at }, digits: { "482913" })
        guard case .awaitingConfirmation(let pending) = result else {
            Issue.record("expected a request awaiting confirmation, got \(result)")
            throw CancellationError()
        }
        return pending
    }

    @Test func aConfirmInviteRedeemsIntoARequestSshdIgnores() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        let pending = try pendingRequest(phones, id, at: Self.day.addingTimeInterval(60))
        let deadline = Self.day.addingTimeInterval(60 + AuthorizedPhones.confirmWindow)
        #expect(pending == PendingPhone(id: id, name: "Pocket", digits: "482913", expires: deadline))
        #expect(try contents() == "#agterm-confirm:\(id.uuidString.lowercased()):\(Int(deadline.timeIntervalSince1970)):482913 "
            + "ecdsa-sha2-nistp256 \(Self.blob1) Pocket\n")
        #expect(try phones.list().isEmpty)
        #expect(try phones.inviteState(id) == .confirming(pending))
        #expect(try phones.confirmation(id, key: try key(Self.blob1)) == .waiting(pending))
    }

    // regression: a name opening with a combining mark fused with the delimiter before it and hid a live key
    @Test func aNameOpeningWithACombiningMarkStaysListedAndRemovable() throws {
        let phones = AuthorizedPhones(file: file)
        let (plain, confirmed) = (UUID(), UUID())
        let name = "\u{0301}Pocket"
        try phones.addInvite(invite(plain), redeemer: Self.redeemer, now: Self.day)
        let first = try added(try phones.redeem(plain, key: try key(Self.blob1), name: name, now: { Self.day }))
        try phones.addInvite(invite(confirmed), redeemer: Self.redeemer, confirm: true, now: Self.day)
        let request = try phones.redeem(confirmed, key: try key(Self.blob2), name: name, now: { Self.day }, digits: { "482913" })
        guard case .awaitingConfirmation(let pending) = request else {
            Issue.record("expected a request awaiting confirmation, got \(request)")
            return
        }
        #expect(pending.name == name)
        let second = try added(try phones.confirm(confirmed, now: { Self.day }))
        #expect(second.name == name)
        #expect(try phones.list() == [first, second])
        #expect(try phones.remove(plain)?.phone == first)
        #expect(try phones.remove(confirmed)?.phone == second)
        #expect(try phones.list().isEmpty)
    }

    @Test func aConfirmPastTheRequestsDeadlineAddsNothingAndRemovesIt() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        let pending = try pendingRequest(phones, id)
        #expect(throws: AuthorizedPhones.Failure.confirmationExpired) { try phones.confirm(id, now: { pending.expires }) }
        #expect(try contents().isEmpty)
        #expect(try phones.list().isEmpty)
    }

    @Test func aSecondRedeemOfAConfirmInviteGetsNoRequest() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        let pending = try pendingRequest(phones, id)
        #expect(throws: AuthorizedPhones.Failure.noInvite) {
            try phones.redeem(id, key: try key(Self.blob2), name: "Thief", now: { Self.day }, digits: { "000000" })
        }
        #expect(try phones.inviteState(id) == .confirming(pending))
    }
}

extension AuthorizedPhones {
    func add(_ key: PhoneKey, name: String, now: Date = Date()) throws -> Addition {
        let invite = PairingInvite(id: UUID(), seed: Data(repeating: 1, count: 32), publicKey: PairingInviteTests.publicKey,
                                   expires: now.addingTimeInterval(PairingInvite.lifetime))
        try addInvite(invite, redeemer: AuthorizedPhonesTests.redeemer, now: now)
        return try redeem(invite.id, key: key, name: name, now: { now })
    }
}
