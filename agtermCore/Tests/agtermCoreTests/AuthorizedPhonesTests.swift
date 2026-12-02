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

    @Test func installParsesThePastedKeyAndWordsEveryRefusal() throws {
        let phones = AuthorizedPhones(file: file)
        #expect(throws: AuthorizedPhones.InstallRefusal(description: PhoneKey.Refusal.notOneKey.message)) {
            try phones.install("ecdsa-sha2-nistp256", name: "phone")
        }
        #expect(throws: AuthorizedPhones.InstallRefusal(description: AuthorizedPhones.Failure.emptyName.message)) {
            try phones.install("ecdsa-sha2-nistp256 \(Self.blob1)", name: " ")
        }
        guard case .added(let phone) = try phones.install("ecdsa-sha2-nistp256 \(Self.blob1) c", name: "phone") else {
            throw CancellationError()
        }
        #expect(try phones.list() == [phone])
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
}
