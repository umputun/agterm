#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import agtermCore

struct HubInstallTests {
    @Test func aReleaseIsInstalledFromAddressesBuiltOfItsVersion() throws {
        let hub = try Fixture()
        defer { hub.remove() }
        try hub.release(archive: hub.signedArchive())

        #expect(hub.install.installed() == nil)
        #expect(try hub.install.install() == hub.target.path)
        #expect(hub.install.installed() == hub.target.path)
        #expect(FileManager.default.contentsEqual(atPath: hub.target.path, andPath: "/usr/bin/true"))
        #expect(hub.asked == [
            "https://api.github.com/repos/umputun/agterm-hub/releases/latest",
            "https://github.com/umputun/agterm-hub/releases/download/v1.2.3/agterm-hub_1.2.3_checksums.txt",
            "https://github.com/umputun/agterm-hub/releases/download/v1.2.3/agterm-hub_1.2.3_darwin_arm64.tar.gz",
        ])
    }

    @Test func aDownloadThatDoesNotMatchItsChecksumIsNotInstalled() throws {
        let hub = try Fixture()
        defer { hub.remove() }
        try hub.release(archive: hub.signedArchive(), digest: String(repeating: "ab", count: 32))

        #expect(throws: HubInstall.Failure.self) { try hub.install.install() }
        #expect(!FileManager.default.fileExists(atPath: hub.target.path))
    }

    @Test func aProgramOfAnotherSignerIsNotInstalled() throws {
        let hub = try Fixture()
        defer { hub.remove() }
        hub.signer = HubInstall.signer
        try hub.release(archive: hub.signedArchive())

        #expect(throws: HubInstall.Failure.self) { try hub.install.install() }
        #expect(!FileManager.default.fileExists(atPath: hub.target.path))
    }

    @Test func aLinkInTheArchiveIsNotInstalled() throws {
        let hub = try Fixture()
        defer { hub.remove() }
        try hub.release(archive: hub.archive { try FileManager.default.createSymbolicLink(atPath: $0.path, withDestinationPath: "/bin/sh") })

        #expect(throws: HubInstall.Failure.self) { try hub.install.install() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: hub.target.deletingLastPathComponent().path).isEmpty)
    }

    @Test func aFileOfTheUserInItsPlaceStays() throws {
        let hub = try Fixture()
        defer { hub.remove() }
        try FileManager.default.createDirectory(at: hub.target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "mine".write(to: hub.target, atomically: true, encoding: .utf8)

        #expect(throws: HubInstall.Failure.self) { try hub.install.install() }
        #expect(try String(contentsOf: hub.target, encoding: .utf8) == "mine")
        #expect(hub.asked.isEmpty)
    }

    @Test(arguments: ["1.2.3", "v1.2", "v1.2.3-rc1", "v1.2.3/../../../other", "v1.2.3\n", "v١.2.3"])
    func aTagThatIsNoPlainVersionIsRefused(_ tag: String) throws {
        #expect(HubInstall.version(latest: try JSONEncoder().encode(["tag_name": tag])) == nil)
    }

    @Test func homebrewInstallsWhereThereIsOneAndItsLastLinesExplainAFailure() throws {
        let hub = try Fixture()
        defer { hub.remove() }
        let program = hub.folder.appendingPathComponent("agterm-hub").path
        try hub.brew("""
        [ "$*" = "install --cask umputun/apps/agterm-hub" ] || exit 2
        for line in 1 2 3 4 5 6; do echo "line $line"; done
        printf '\\033[31mError:\\033[0m no such cask\\n' >&2
        exit 1
        """)
        let failure = #expect(throws: HubInstall.Failure.self) { try hub.install.install() }
        #expect(failure?.message.contains("line 3\nline 4\nline 5\nline 6\nError: no such cask\n") == true)
        #expect(failure?.message.contains("line 2") == false)

        try hub.brew("printf '#!/bin/sh\\n' > '\(program)'; chmod +x '\(program)'")
        #expect(try hub.install.install() == program)
        #expect(hub.asked.isEmpty)
    }
}

private final class Fixture: @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-install-\(UUID().uuidString)")
    let folder: URL
    let target: URL
    var signer = "anchor apple"
    private(set) var asked: [String] = []
    private var files: [String: Data] = [:]

    init() throws {
        folder = root.appendingPathComponent("brew")
        target = root.appendingPathComponent("home/.local/bin/agterm-hub")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    var install: HubInstall {
        HubInstall(target: target, folders: [folder.path, target.deletingLastPathComponent().path],
                   environment: ["PATH": "/usr/bin:/bin"], signer: signer, download: { [self] url, file, _ in
                       asked.append(url.absoluteString)
                       try files[url.lastPathComponent, default: Data()].write(to: file)
                   })
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func release(archive: Data, digest: String? = nil) {
        let name = "agterm-hub_1.2.3_darwin_arm64.tar.gz"
        let digest = digest ?? SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        files = ["latest": Data(#"{"tag_name": "v1.2.3"}"#.utf8), name: archive, "agterm-hub_1.2.3_checksums.txt": Data("\(digest)  \(name)\n".utf8)]
    }

    func signedArchive() throws -> Data {
        try archive { try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: $0.path) }
    }

    func archive(_ make: (URL) throws -> Void) throws -> Data {
        let stage = root.appendingPathComponent("stage"), file = root.appendingPathComponent("archive.tar.gz")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try make(stage.appendingPathComponent("agterm-hub"))
        let tar = try Process.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-C", stage.path, "-czf", file.path, "agterm-hub"])
        tar.waitUntilExit()
        return try Data(contentsOf: file)
    }

    func brew(_ script: String) throws {
        let brew = folder.appendingPathComponent("brew")
        try "#!/bin/sh\n\(script)\n".write(to: brew, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
    }
}
#endif
