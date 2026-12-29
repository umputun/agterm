import Foundation
import Testing
@testable import agtermCore

struct FolderOwnerTests {
    @Test func aViewerReadsNothingOutsideTheOpenedFolder() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let root = base.path + "/open", png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try fm.createDirectory(atPath: root + "/docs", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: root + "/sub/.git", withIntermediateDirectories: true)
        for file in ["open/a.png", "secret.png", "open/sub/.git/b.png"] { try png.write(to: base.appendingPathComponent(file)) }
        try fm.createSymbolicLink(atPath: root + "/out.png", withDestinationPath: base.path + "/secret.png")
        try fm.createSymbolicLink(atPath: root + "/up", withDestinationPath: base.path)
        try fm.createSymbolicLink(atPath: root + "/in.png", withDestinationPath: "a.png")
        let owner = FolderOwner(folder: root)
        guard case .opened = owner.answer(.open(root: nil)) else { throw CancellationError() }
        func file(_ path: String) -> String? {
            guard case .file(let file) = owner.answer(.file(root: root, path: path, showsDiff: false)) else { return nil }
            return file.path
        }

        #expect(file("a.png") != nil && file("in.png") != nil)
        #expect(owner.content(root + "/a.png") != nil)
        for refused in ["out.png", "up/secret.png", "../secret.png", "docs/../../secret.png", "sub/.git/b.png", ""] {
            #expect(file(refused) == nil, "\(refused)")
            #expect(owner.content(root + "/" + refused) == nil, "\(refused)")
        }
        let cards = base.path + "/cards.json"
        for (card, opens) in [("in.png", true), ("out.png", false), ("up/secret.png", false)] {
            try Data(#"[{"kind": "remark", "text": "x", "path": "\#(card)", "lines": null}]"#.utf8).write(to: URL(fileURLWithPath: cards))
            let source = try? ReviewSource.read(ReviewOpenRequest(kind: .folder, file: root, path: root, cards: cards), in: base)
            #expect((source != nil) == opens, "\(card)")
        }
        for other in [base.path, "/"] {
            guard case .failed = owner.answer(.open(root: other)) else { throw CancellationError() }
            guard case .failed = owner.answer(.list(root: other, scope: .init(open: [], ignored: true), known: nil, shown: nil)) else { throw CancellationError() }
        }
    }

    @Test func aFolderThatGoesAwayIsNotReadAsAnEmptyOne() throws {
        let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let root = base.path + "/open"
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: URL(fileURLWithPath: root + "/a.txt"))
        let owner = FolderOwner(folder: root)
        _ = owner.answer(.open(root: nil))
        func files() -> [String]? {
            guard case .listed(_, let listing?, _) = owner.answer(.list(root: root, scope: .init(open: [], ignored: false), known: nil, shown: nil)) else { return nil }
            return listing.entries.map(\.path)
        }
        #expect(files() == ["a.txt"])
        try fm.moveItem(atPath: root, toPath: base.path + "/away")
        #expect(files() == nil)
        #expect(files() == nil)
        try fm.moveItem(atPath: base.path + "/away", toPath: root)
        #expect(files() == ["a.txt"])
    }
}
