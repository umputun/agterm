import Foundation
import Testing
@testable import agtermCore

struct PasteStagingTests {
    @Test func aRootThatIsASymlinkOrNotPrivateIsRefused() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let real = dir.root.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let link = dir.root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        #expect(throws: PasteStaging.Failure.unsafeRoot(link.path)) {
            try PasteStaging(root: link).stage(image: Data([1]), name: "a.png")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: real.path)
        #expect(throws: PasteStaging.Failure.unsafeRoot(real.path)) {
            try PasteStaging(root: real).stage(image: Data([1]), name: "a.png")
        }
    }

    @Test func anEntryIsNeverCreatedOverAnExistingName() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let folder = dir.root.path + "/batch"
        try PasteStaging.makeDirectory(folder)
        var batch = PasteStaging.Batch(folder: folder)
        let header = PasteBundle.Header(root: 0, path: "x.txt", kind: .file, size: 0)
        try batch.create(header) { _ in }

        #expect(throws: PasteStaging.Failure.exists("x.txt")) {
            try batch.create(PasteBundle.Header(root: 0, path: "x.txt", kind: .file, size: 0)) { _ in }
        }
        #expect(throws: PasteStaging.Failure.exists("0")) { try PasteStaging.makeDirectory(folder + "/0") }
    }

    @Test func stagingRemovesPastesOlderThanTheRetention() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let root = dir.root.appendingPathComponent("paste")
        let old = try PasteStaging(root: root).stage(image: Data([1]), name: "old.png")
        let keep = root.appendingPathComponent("not-a-paste")
        try FileManager.default.createDirectory(at: keep, withIntermediateDirectories: false)

        let later = Date().addingTimeInterval(PasteStaging.retention + 60)
        let fresh = try PasteStaging(root: root, now: { later }).stage(image: Data([2]), name: "new.png")

        #expect(!FileManager.default.fileExists(atPath: old))
        #expect(FileManager.default.fileExists(atPath: fresh))
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }
}
