import Foundation
import Testing
@testable import agtermCore

struct OpenerStagingTests {
    @Test(arguments: ["", ".", "..", "a/b.md", "a\0.md", "a\n.xlsx", "a\u{1b}.xlsx"])
    func anUnsafeNameStagesNothing(name: String) throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let staging = OpenerStaging(root: dir.root.appendingPathComponent("open"))

        #expect(throws: OpenerStaging.Failure.unsafeName) { try staging.stage(name: name, data: Data("x".utf8), size: 1) }
        #expect(try stagedFolders(staging).isEmpty)
        #expect(!PresentationLinkSnapshot(click: UUID(), token: "tok", name: name, size: 1).isAcceptable)
    }

    @Test func onlyACopyNoPageShowsIsQuarantinedAndItsSizeIsCapped() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let staging = OpenerStaging(root: dir.root.appendingPathComponent("open"))

        let sheet = try staging.stage(name: "report.xlsx", data: Data("x".utf8), size: 1)
        let notes = try staging.stage(name: "notes.md", data: Data("x".utf8), size: 1)

        #if os(macOS)
        #expect(getxattr(sheet, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        #expect(getxattr(notes, "com.apple.quarantine", nil, 0, 0, 0) == -1)
        #endif
        #expect(throws: OpenerStaging.Failure.tooLarge) {
            try staging.stage(name: "report.xlsx", data: Data(), size: 64 << 20 + 1)
        }
        #expect(throws: OpenerStaging.Failure.tooLarge) {
            try staging.stage(name: "notes.md", data: Data(), size: MarkdownPage.maxBytes + 1)
        }
    }

    @Test func aSavedCopyIsQuarantinedAndReplacesAFileButNotAFolder() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let staging = OpenerStaging(root: dir.root.appendingPathComponent("open"))
        let copy = try staging.stage(name: "run.sh", data: Data("new".utf8), size: 3, save: true)
        let created = dir.root.appendingPathComponent("created.sh")
        let replaced = try dir.file("replaced.sh", "old")

        for target in [created, replaced] {
            try staging.save(copy, to: target)
            #expect(try String(contentsOf: target, encoding: .utf8) == "new")
        }
        #expect(throws: OpenerStaging.Failure.self) { try staging.save(copy, to: dir.root) }

        #if os(macOS)
        for path in [copy, created.path, replaced.path] {
            #expect(getxattr(path, "com.apple.quarantine", nil, 0, 0, 0) > 0, "\(path)")
        }
        #endif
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
