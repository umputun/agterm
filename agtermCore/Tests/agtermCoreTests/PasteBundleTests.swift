import Foundation
import Testing
@testable import agtermCore

struct PasteBundleTests {
    @Test func aFoldersSymlinksAreSkippedAndAnOfferedSymlinkIsRefused() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let target = try dir.file("target.txt", "t")
        let folder = try dir.folder("f", files: ["real.txt": "r"])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: target)
        let link = dir.root.appendingPathComponent("top-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let elsewhere = try dir.folder("elsewhere", files: ["secret.txt": "s"])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("dirlink"), withDestinationURL: elsewhere)

        #expect(try PasteBundle.entries(files: [folder]).map(\.header.path) == ["f", "f/real.txt"])
        #expect(throws: PasteBundle.Failure.unsupported("top-link")) { try PasteBundle.entries(files: [link]) }
    }

    // regression: an unreadable subfolder was skipped, so the paste reported a folder with that part missing
    @Test(.enabled(if: geteuid() != 0, "root reads a mode-000 folder"))
    func anUnreadableSubfolderFailsTheWalk() throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        let folder = try dir.folder("f", files: ["ok.txt": "o", "locked/hidden.txt": "h"])
        let locked = folder.appendingPathComponent("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }

        #expect(throws: PasteBundle.Failure.unreadable("locked")) { try PasteBundle.entries(files: [folder]) }
    }

    @Test(arguments: [
        ("agterm-paste 2\n", PasteBundle.Failure.unsupportedVersion),
        ("agterm-paste 1\n", .empty),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"../x\",\"kind\":\"file\",\"size\":0}\n", .badPath("../x")),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"dir\",\"size\":0}\n{\"root\":0,\"path\":\"a/../x\",\"kind\":\"file\",\"size\":0}\n",
         .badPath("a/../x")),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"/etc\",\"kind\":\"dir\",\"size\":0}\n", .badPath("/etc")),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"dir\",\"size\":0}\n{\"root\":0,\"path\":\"b/c\",\"kind\":\"file\",\"size\":0}\n",
         .badPath("b/c")),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"file\",\"size\":0}\n{\"root\":0,\"path\":\"a/c\",\"kind\":\"file\",\"size\":0}\n",
         .badPath("a/c")),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"dir\",\"size\":0}\n{\"root\":0,\"path\":\"a/c\",\"kind\":\"dir\",\"size\":0}\n"
            + "{\"root\":0,\"path\":\"a/c\",\"kind\":\"dir\",\"size\":0}\n", .duplicate("a/c")),
        ("agterm-paste 1\n{\"root\":1,\"path\":\"a\",\"kind\":\"file\",\"size\":0}\n", .malformedHeader),
        ("agterm-paste 1\nnot json\n", .malformedHeader),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"file\",\"size\":5}\nabc", .truncated),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"file\",\"size\":0}", .truncated),
        ("agterm-paste 1\n{\"root\":0,\"path\":\"a\",\"kind\":\"file\",\"size\":11}\n", .tooLarge(10)),
    ])
    func theReaderRefusesWhatItCannotPlaceSafely(raw: String, failure: PasteBundle.Failure) throws {
        let dir = try PasteFixture()
        defer { dir.cleanUp() }
        #expect(throws: failure) { try dir.drain(Data(raw.utf8), limits: .init(totalBytes: 10, entries: 10)) }
    }
}

struct PasteFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func file(_ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func folder(_ name: String, files: [String: String]) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (path, text) in files { _ = try file(name + "/" + path, text) }
        return url
    }

    func bundle(_ entries: [PasteBundle.Entry]) throws -> URL {
        let url = root.appendingPathComponent("bundle-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try PasteBundle.write(entries, to: handle)
        return url
    }

    func raw(_ data: Data) throws -> FileHandle {
        let url = root.appendingPathComponent("raw-\(UUID().uuidString)")
        try data.write(to: url)
        return try FileHandle(forReadingFrom: url)
    }

    func drain(_ data: Data, limits: PasteBundle.Limits = .standard) throws {
        var reader = PasteBundle.Reader(handle: try raw(data), limits: limits)
        let sink = open("/dev/null", O_WRONLY)
        defer { close(sink) }
        while let header = try reader.next() {
            if header.kind == .file { try reader.copyBody(to: sink) }
        }
    }
}
