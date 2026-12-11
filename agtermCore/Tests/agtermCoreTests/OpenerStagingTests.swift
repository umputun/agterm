import Foundation
import Testing
@testable import agtermCore

struct OpenerStagingTests {
    @Test(arguments: ["", ".", "..", "a/b.md", "a\0.md"])
    func anUnsafeNameStagesNothing(name: String) throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let staging = OpenerStaging(root: dir.root.appendingPathComponent("open"))

        #expect(throws: OpenerStaging.Failure.unsafeName) { try staging.stage(name: name, data: Data("x".utf8), size: 1) }
        #expect(try stagedFolders(staging).isEmpty)
    }

    @Test func sweepAndRemoveLeaveEverythingUnderARootThatIsNotPrivate() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let target = dir.root.appendingPathComponent("target")
        let old = target.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: old.path)
        let link = dir.root.appendingPathComponent("open")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let staging = OpenerStaging(root: link)

        staging.sweep()
        staging.remove(link.appendingPathComponent(old.lastPathComponent).appendingPathComponent("a.md").path)

        #expect(FileManager.default.fileExists(atPath: old.path))
    }

    private func stagedFolders(_ staging: OpenerStaging) throws -> [String] {
        guard FileManager.default.fileExists(atPath: staging.root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: staging.root.path)
    }
}
