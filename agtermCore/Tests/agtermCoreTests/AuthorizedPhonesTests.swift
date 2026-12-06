import Foundation
import Testing
@testable import agtermCore

@Suite struct AuthorizedPhonesTests {
    static let blob1 = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
    static let blob2 = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ="
    static let blob3 = "AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBPFB5udIdjQWXYaN8v58krww8PiD1C6r1B+IVYONNt48mlyFutGR50vhQW5cfE8iilshMdPye7jTNrnmvE+ILG8="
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

    @Test func aKeyWithTrailingBytesInItsBlobIsRefused() throws {
        var blob = try #require(Data(base64Encoded: Self.blob1))
        blob.append(0)
        #expect(throws: PhoneKey.Refusal.malformed) { try PhoneKey.parse("ecdsa-sha2-nistp256 \(blob.base64EncodedString())") }
    }

    @Test func addCreatesTheDirectoryAndFileWithPrivateModesAndOneRestrictedLine() throws {
        let phones = AuthorizedPhones(file: file)
        let phone = try added(try phones.add(try key(Self.blob1), name: "Eugene's iPhone", now: Self.day))

        #expect(try mode(file.deletingLastPathComponent().path) == 0o700)
        #expect(try mode(file.path) == 0o600)
        #expect(phone.name == "EugenesiPhone")
        #expect(try contents() == "restrict,pty ecdsa-sha2-nistp256 \(Self.blob1) agterm-phone:\(phone.id.uuidString.lowercased()):\(phone.paired):EugenesiPhone\n")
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
        expected.append(Data("restrict,pty ecdsa-sha2-nistp256 \(Self.blob1) \(AuthorizedPhones.comment(phone))\n".utf8))
        #expect(after == expected)
        #expect(try mode(file.path) == 0o400)

        _ = try phones.remove(phone.id)
        var restored = original
        restored.append(0x0A)
        #expect(try Data(contentsOf: file) == restored)
    }

    @Test func removingTheOnlyLineLeavesAnEmptyFile() throws {
        let phones = AuthorizedPhones(file: file)
        let phone = try added(try phones.add(try key(Self.blob1), name: "phone"))
        #expect(try phones.remove(phone.id)?.phone == phone)
        #expect(try contents() == "")
        #expect(try phones.remove(phone.id) == nil)
    }

    @Test func theSameKeyTwiceIsAlreadyAddedAndKeepsOneLine() throws {
        let phones = AuthorizedPhones(file: file)
        let first = try added(try phones.add(try key(Self.blob1), name: "phone"))
        #expect(try phones.add(try key(Self.blob1, comment: "other"), name: "renamed") == .alreadyAdded(first))
        #expect(try phones.list() == [first])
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

    @Test func removingAnUnterminatedLastEntryKeepsTheLineFeedOfTheLineBefore() throws {
        let phones = AuthorizedPhones(file: file)
        let phone = try added(try phones.add(try key(Self.blob1), name: "phone"))
        try write("ssh-ed25519 AAAA x\n" + String(try contents().dropLast()))

        _ = try phones.remove(phone.id)

        #expect(try contents() == "ssh-ed25519 AAAA x\n")
    }

    @Test func aMissingFinalNewlineGetsOneAndLinesAreNotJoined() throws {
        try write("ssh-ed25519 AAAA last")
        let phone = try added(try AuthorizedPhones(file: file).add(try key(Self.blob1), name: "phone"))
        #expect(try contents() == "ssh-ed25519 AAAA last\nrestrict,pty ecdsa-sha2-nistp256 \(Self.blob1) \(AuthorizedPhones.comment(phone))\n")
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

    @Test func onlyAPhoneAgtermInstalledCountsAsPaired() throws {
        #expect(!AuthorizedPhones.anyPaired(file: file))
        try write("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El agterm-phone:x\n")
        #expect(!AuthorizedPhones.anyPaired(file: file))

        try AuthorizedPhones.entryLine(AuthorizedPhone(id: UUID(), paired: "2026-12-06", name: "Pocket"), blob: try key(Self.blob1).blob)
            .write(to: file)

        #expect(AuthorizedPhones.anyPaired(file: file))
    }

    @Test func listAndRemoveOnAMissingFileCreateNothing() throws {
        let phones = AuthorizedPhones(file: file)
        #expect(try phones.list().isEmpty)
        #expect(try phones.remove(UUID()) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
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

    @Test func aFirstAddThroughASymlinkedSSHDirectoryCreatesTheFileInItsTarget() throws {
        let real = root.appendingPathComponent("dotfiles/ssh")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file.deletingLastPathComponent(), withDestinationURL: real)

        _ = try added(try AuthorizedPhones(file: file).add(try key(Self.blob1), name: "phone"))

        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("authorized_keys").path))
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("authorized_keys.agterm-lock").path))
    }

    @Test func aDanglingFileLinkIsRefusedAndLeftIntact() throws {
        let missing = root.appendingPathComponent("gone/authorized_keys").path
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: missing)
        let phones = AuthorizedPhones(file: file)

        #expect(throws: AuthorizedPhones.Failure.danglingLink(file.path)) { try phones.add(try key(Self.blob1), name: "phone") }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: file.path) == missing)
        #expect(!FileManager.default.fileExists(atPath: missing))
    }

    @Test func aTargetOwnedByAnotherUserIsRefused() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign = try foreignFile()
        let before = try Data(contentsOf: URL(fileURLWithPath: foreign))
        try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: foreign)
        let real = try #require(realpath(foreign, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) })
        #expect(throws: AuthorizedPhones.Failure.notOwned(real)) {
            try AuthorizedPhones(file: file).add(try key(Self.blob1), name: "phone")
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: foreign)) == before)
    }

    // a file this user does not own: root owns /etc/hosts, so under root a temporary file is given away instead
    private func foreignFile() throws -> String {
        guard getuid() == 0 else { return "/etc/hosts" }
        let path = root.appendingPathComponent("foreign").path
        try Data("x\n".utf8).write(to: URL(fileURLWithPath: path))
        guard chown(path, 65534, 65534) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        return path
    }

    @Test func aNameThatCleansToNothingIsRefused() throws {
        #expect(throws: AuthorizedPhones.Failure.emptyName) { try AuthorizedPhones(file: file).add(try key(Self.blob1), name: " '\"\t ") }
        #expect(AuthorizedPhones.cleanName("a b\u{7}c\u{201c}d\u{2019}e:f") == "abcde:f")
    }

    @Test func twoWritersAtOnceBothLand() async throws {
        try write("ssh-ed25519 AAAA x\n")
        let phones = AuthorizedPhones(file: file)
        let keys = [try key(Self.blob1), try key(Self.blob2), try key(Self.blob3)]
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, key) in keys.enumerated() {
                group.addTask { _ = try phones.add(key, name: "p\(index)") }
            }
            try await group.waitForAll()
        }
        #expect(Set(try phones.list().map(\.name)) == ["p0", "p1", "p2"])
        #expect(try contents().hasPrefix("ssh-ed25519 AAAA x\n"))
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

    @Test func addInviteRefusesARedeemerPathItCannotQuote() {
        let phones = AuthorizedPhones(file: file)
        for path in ["agtermctl", "/a'b/agtermctl", "/a\"b/agtermctl", "/a\\b"] {
            #expect(throws: AuthorizedPhones.Failure.self) { try phones.addInvite(invite(), redeemer: path, now: Self.day) }
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func redeemReplacesTheInviteRowInPlaceWithThePhoneEntry() throws {
        try write("ssh-ed25519 AAAA first\n")
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        try write(try contents() + "ssh-ed25519 BBBB last\n")
        let phone = try added(try phones.redeem(id, key: try key(Self.blob1), name: "Pocket", now: { Self.day.addingTimeInterval(60) }))
        #expect(phone.id == id)
        #expect(phone.name == "Pocket")
        let lines = try contents().split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[0] == "ssh-ed25519 AAAA first")
        #expect(lines[1].hasPrefix("restrict,pty ecdsa-sha2-nistp256 \(Self.blob1) agterm-phone:\(id.uuidString.lowercased()):"))
        #expect(lines[2] == "ssh-ed25519 BBBB last")
    }

    @Test func anInviteRedeemsOnce() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        _ = try phones.redeem(id, key: try key(Self.blob1), name: "a", now: { Self.day })
        let before = try contents()
        #expect(throws: AuthorizedPhones.Failure.noInvite) { try phones.redeem(id, key: try key(Self.blob2), name: "b", now: { Self.day }) }
        #expect(try contents() == before)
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

    @Test func aNameIsCutToItsLimit() {
        #expect(AuthorizedPhones.cleanName(String(repeating: "n", count: 200)).count == AuthorizedPhones.nameLimit)
    }

    @Test func redeemingAKeyAgtermAlreadyInstalledKeepsItsEntryAndUsesTheInvite() throws {
        let phones = AuthorizedPhones(file: file)
        let existing = try added(try phones.add(try key(Self.blob1), name: "Old", now: Self.day))
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        #expect(try phones.redeem(id, key: try key(Self.blob1), name: "New", now: { Self.day }) == .alreadyAdded(existing))
        #expect(try phones.list() == [existing])
        #expect(!(try contents()).contains("agterm-pairing"))
    }

    @Test func redeemRefusesAKeyOnALineAgtermDidNotWriteAndEndsTheCode() throws {
        let foreign = "ecdsa-sha2-nistp256 \(Self.blob1) mine\n"
        try write(foreign)
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        #expect(throws: AuthorizedPhones.Failure.keyAddedElsewhere) { try phones.redeem(id, key: try key(Self.blob1), name: "a", now: { Self.day }) }
        #expect(try contents() == foreign)
        #expect(try phones.inviteState(id) == .gone)
    }

    @Test func addInviteSweepsExpiredInvitesAndRemoveInviteTakesOnlyItsOwn() throws {
        let phones = AuthorizedPhones(file: file)
        let (stale, kept, fresh) = (UUID(), UUID(), UUID())
        try phones.addInvite(invite(stale, expires: Self.day.addingTimeInterval(10)), redeemer: Self.redeemer, now: Self.day)
        try phones.addInvite(invite(kept, expires: Self.day.addingTimeInterval(900)), redeemer: Self.redeemer, now: Self.day)
        try phones.addInvite(invite(fresh, expires: Self.day.addingTimeInterval(600)), redeemer: Self.redeemer, now: Self.day.addingTimeInterval(20))
        let text = try contents()
        #expect(!text.contains(stale.uuidString.lowercased()))
        #expect(text.contains(kept.uuidString.lowercased()))
        #expect(try phones.removeInvite(fresh))
        #expect(try !phones.removeInvite(fresh))
        #expect(try contents().contains(kept.uuidString.lowercased()))
        #expect(!(try contents()).contains(fresh.uuidString.lowercased()))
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

    @Test func aLookalikeRowSurvivesTheSweepAndCancel() throws {
        let id = UUID()
        let marker = "agterm-pairing:\(id.uuidString.lowercased()):1"
        let lookalikes = [
            "ssh-ed25519 \(PairingInviteTests.publicKey) \(marker)",
            "restrict,command=\"/bin/sh\" ssh-ed25519 \(PairingInviteTests.publicKey) \(marker)",
            "restrict,command=\"'\(Self.redeemer)' phone redeem \(UUID().uuidString.lowercased())\",expiry-time=\"20000101000000\" "
                + "ssh-ed25519 \(PairingInviteTests.publicKey) \(marker)",
        ]
        try write(lookalikes.joined(separator: "\n") + "\n")
        let phones = AuthorizedPhones(file: file)
        try phones.addInvite(invite(), redeemer: Self.redeemer, now: Self.day)
        #expect(try !phones.removeInvite(id))
        #expect(try phones.inviteState(id) == .gone)
        #expect(try contents().hasPrefix(lookalikes.joined(separator: "\n") + "\n"))
    }

    @Test func inviteStateFollowsTheInviteFromPendingToItsPhone() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        #expect(try phones.inviteState(id) == .gone)
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        #expect(try phones.inviteState(id) == .pending)
        let phone = try added(try phones.redeem(id, key: try key(Self.blob1), name: "Pocket", now: { Self.day }))
        #expect(try phones.inviteState(id) == .added(phone))
        let again = UUID()
        try phones.addInvite(invite(again), redeemer: Self.redeemer, now: Self.day)
        _ = try phones.redeem(again, key: try key(Self.blob1), name: "Pocket", now: { Self.day })
        #expect(try phones.inviteState(again) == .gone)
    }

    @Test func redeemReadsTheClockOnlyOnceItHoldsTheLock() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, now: Self.day)
        var reads = 0
        var locked = false
        let lockPath = file.path + ".agterm-lock"
        #expect(throws: AuthorizedPhones.Failure.inviteExpired) {
            try phones.redeem(id, key: try key(Self.blob1), name: "a") {
                reads += 1
                let fd = open(lockPath, O_RDONLY)
                defer { if fd >= 0 { close(fd) } }
                locked = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK
                return Self.day.addingTimeInterval(301)
            }
        }
        #expect(reads == 1)
        #expect(locked)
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

    @Test func confirmTurnsTheRequestIntoThePhoneEntry() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        _ = try pendingRequest(phones, id)
        let phone = try added(try phones.confirm(id, now: { Self.day.addingTimeInterval(30) }))
        #expect(phone.id == id)
        #expect(try contents().hasPrefix("restrict,pty ecdsa-sha2-nistp256 \(Self.blob1) agterm-phone:\(id.uuidString.lowercased()):"))
        #expect(try phones.confirmation(id, key: try key(Self.blob1)) == .added(phone))
        #expect(try !phones.decline(id))
        #expect(try phones.list() == [phone])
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

    @Test func declineEndsTheRequestAndAConfirmAfterItAddsNothing() throws {
        try write("ssh-ed25519 AAAA mine\n")
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        _ = try pendingRequest(phones, id)
        #expect(try phones.decline(id))
        #expect(try contents() == "ssh-ed25519 AAAA mine\n")
        #expect(try phones.confirmation(id, key: try key(Self.blob1)) == .ended)
        #expect(throws: AuthorizedPhones.Failure.confirmationEnded) { try phones.confirm(id, now: { Self.day }) }
    }

    @Test func aConfirmPastTheRequestsDeadlineAddsNothingAndRemovesIt() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        let pending = try pendingRequest(phones, id)
        #expect(throws: AuthorizedPhones.Failure.confirmationExpired) { try phones.confirm(id, now: { pending.expires }) }
        #expect(try contents().isEmpty)
        #expect(try phones.list().isEmpty)
    }

    @Test func aKeyAgtermAddsWhileTheRequestWaitsIsAlreadyAdded() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        _ = try pendingRequest(phones, id)
        let existing = try added(try phones.add(try key(Self.blob1), name: "Other", now: Self.day))
        #expect(try phones.confirm(id, now: { Self.day }) == .alreadyAdded(existing))
        #expect(try phones.list() == [existing])
        #expect(try phones.confirmation(id, key: try key(Self.blob1)) == .alreadyAdded(existing))
    }

    @Test func aKeyOnAForeignLineWhileTheRequestWaitsEndsIt() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        _ = try pendingRequest(phones, id)
        let foreign = "ecdsa-sha2-nistp256 \(Self.blob1) mine\n"
        try write(try contents() + foreign)
        #expect(throws: AuthorizedPhones.Failure.keyAddedElsewhere) { try phones.confirm(id, now: { Self.day }) }
        #expect(try contents() == foreign)
        #expect(try phones.confirmation(id, key: try key(Self.blob1)) == .ended)
    }

    @Test func aConfirmInviteForAKeyAgtermAlreadyInstalledAsksNothing() throws {
        let phones = AuthorizedPhones(file: file)
        let existing = try added(try phones.add(try key(Self.blob1), name: "Old", now: Self.day))
        let id = UUID()
        try phones.addInvite(invite(id), redeemer: Self.redeemer, confirm: true, now: Self.day)
        #expect(try phones.redeem(id, key: try key(Self.blob1), name: "New", now: { Self.day }) == .alreadyAdded(existing))
        #expect(!(try contents()).contains("agterm-confirm"))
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

    @Test func expiredRequestsAreSweptLikeInvites() throws {
        let phones = AuthorizedPhones(file: file)
        let id = UUID()
        let pending = try pendingRequest(phones, id)
        try phones.addInvite(invite(), redeemer: Self.redeemer, now: pending.expires)
        #expect(!(try contents()).contains("agterm-confirm"))
    }

    @Test func confirmationDigitsAreSixRandomDecimalDigits() {
        let drawn = (0..<20).map { _ in AuthorizedPhones.randomDigits() }
        #expect(drawn.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
        #expect(Set(drawn).count > 1)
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
