import Foundation
import Testing
@testable import agtermCore

struct MarkdownPageTests {
    private let folder: String

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-md-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("img"), withIntermediateDirectories: true)
        folder = url.resolvingSymlinksInPath().path
    }

    private func image(_ reference: String, _ path: String) -> MarkdownPage.Image {
        MarkdownPage.Image(reference: reference, path: path)
    }

    private func touch(_ relative: String) throws -> String {
        let path = folder + "/" + relative
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    @Test func theSourceAndTheImageMapStayInertText() {
        let source = "</pre><script>alert(1)</script> <img src=x onerror=y> & \"q\" 'a'"
        let images = MarkdownPage.Embedded(uris: ["data:image/png;base64,AA=="], references: ["a\"><script>": 0])
        let html = MarkdownPage.html(markdown: source, images: images, style: "p{}")

        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img"))
        #expect(html.contains("&lt;/pre&gt;&lt;script&gt;alert(1)&lt;/script&gt; &lt;img src=x onerror=y&gt; &amp; &quot;q&quot; &#39;a&#39;"))
        #expect(html.contains(#"data-images="{&quot;references&quot;:{&quot;a\&quot;&gt;&lt;script&gt;&quot;:0},&quot;uris&quot;:[&quot;data:image\/png;base64,AA==&quot;]}""#))
        #expect(html.contains("default-src 'none'; img-src data:; style-src 'unsafe-inline'"))
        #expect(html.contains("<style>p{}</style>"))
    }

    // regression: a quote or bracket fused with a combining mark is one Character and skipped escaping
    @Test func aMetacharacterFollowedByACombiningMarkIsStillEscaped() {
        let images = MarkdownPage.Embedded(uris: ["data:image/png;base64,AA=="], references: ["x\"\u{301} data-test=1.png": 0])
        let html = MarkdownPage.html(markdown: "<\u{301}b>", images: images, style: "")

        #expect(html.contains("x\\&quot;\u{301} data-test=1.png"))
        #expect(html.contains("&lt;\u{301}b&gt;"))
    }

    @Test(arguments: ["https://x.io/a.png", "data:image/png;base64,AA==", "../outside.png", "~/a.png", "/etc/hosts", "img/missing/../../.."])
    func remoteDataAndEscapingReferencesAreLeftOut(_ reference: String) throws {
        #expect(MarkdownPage.imageReferences(in: "![x](\(reference))", folder: folder).isEmpty)
    }

    @Test func anOutwardSymlinkIsRefusedAndAnInwardOneResolvesToItsTarget() throws {
        let fm = FileManager.default
        let outside = fm.temporaryDirectory.appendingPathComponent("agterm-md-out-\(UUID().uuidString).png").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: outside))
        defer { try? fm.removeItem(atPath: outside) }
        try fm.createSymbolicLink(atPath: folder + "/out.png", withDestinationPath: outside)
        let shot = try touch("img/shot.png")
        try fm.createSymbolicLink(atPath: folder + "/in.png", withDestinationPath: shot)

        let found = MarkdownPage.imageReferences(in: "![o](out.png) ![i](in.png) ![s](img/shot.png)", folder: folder)

        #expect(found == [image("in.png", shot), image("img/shot.png", shot)])
    }

    @Test(arguments: ["../a.png", "/etc/hosts", "~/a.png", "https://x.io/a.png", "", "."])
    func lexicalPathRefusesWhatLeavesTheFolder(_ reference: String) {
        #expect(MarkdownPage.lexicalPath(reference, folder: "/f") == nil)
    }

    @Test func noGrantForTheRootOrHomeFolderOrANonMarkdownTarget() throws {
        let fm = FileManager.default
        let home = try touch("README.md").replacingOccurrences(of: "/README.md", with: "")
        let alias = fm.temporaryDirectory.appendingPathComponent("agterm-md-home-\(UUID().uuidString)").path
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: home)
        defer { try? fm.removeItem(atPath: alias) }
        let notes = try touch("notes.txt")
        try fm.createSymbolicLink(atPath: folder + "/disguised.md", withDestinationPath: notes)

        #expect(MarkdownPage.linkGrant(for: "/README.md") == nil)
        #expect(MarkdownPage.linkGrant(for: folder + "/README.md", home: home) == nil)
        #expect(MarkdownPage.linkGrant(for: alias + "/README.md", home: home) == nil)
        #expect(MarkdownPage.linkGrant(for: folder + "/disguised.md") == nil)
        #expect(MarkdownPage.linkGrant(for: "README.md") == nil)
    }

    @Test func aLinkedDocumentOutsideTheRootOrNotMarkdownIsRefused() throws {
        let fm = FileManager.default
        let grant = MarkdownLinkGrant(path: try touch("README.md"), root: folder)
        let outside = fm.temporaryDirectory.appendingPathComponent("agterm-md-out-\(UUID().uuidString).md").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: outside))
        defer { try? fm.removeItem(atPath: outside) }
        try fm.createSymbolicLink(atPath: folder + "/out.md", withDestinationPath: outside)
        let env = try touch(".env")
        try fm.createSymbolicLink(atPath: folder + "/guide.md", withDestinationPath: env)
        _ = try touch("notes.txt")

        for requested in [folder + "/../x.md", outside, "/etc/x.md", folder + "/out.md", folder + "/guide.md",
                          folder + "/notes.txt", folder, folder + "/", "sub/b.md", "", folder + "/.env\0.md"] {
            #expect(MarkdownPage.linkedDocument(requested, grant: grant) == nil, "\(requested)")
        }
    }

    @Test(arguments: [
        ("https://ex.com/a", true, "web"), ("HTTP://EX.COM", false, "web"), ("mailto:x@y.z", true, "text"),
        ("ftp://x", true, "text"), ("C:/x.md", true, "text"), ("#%D0%B7%D0%B0", false, "fragment:за"), ("#a%23b", true, "fragment:a#b"),
        ("#a#b", true, "text"), ("sub/b.md#x", true, "document:sub/b.md#x"), ("sub/b.md", false, "text"),
        ("../up.md", true, "document:../up.md"), ("/abs.md", true, "text"), ("back%5Cslash.md", true, "document:back\\slash.md"),
        ("my%20doc.MD?q#f", true, "document:my doc.MD#f"), ("notes.txt", true, "text"),
    ])
    func aLinkIsFollowedOnlyAsRenderJsFollowsIt(href: String, links: Bool, expected: String) {
        let found: String = switch MarkdownLink(href, links: links ? .markdown : .none) {
        case .web: "web"
        case .fragment(let slug): "fragment:" + slug
        case .document(let path, let fragment): "document:" + path + (fragment.map { "#" + $0 } ?? "")
        case nil: "text"
        }
        #expect(found == expected)
    }

    @Test func headingSlugsMatchRenderJs() {
        let headings = ["Hello World", "Hello World", "hello-world", "Заголовок Тест", "Cafe\u{301}", "C++ & Rust!", "x-1", "x", "x",
                        "İstanbul", "emoji 🚀 here"]
        #expect(MarkdownLink.slugs(headings) == ["hello-world", "hello-world-1", "hello-world-2", "заголовок-тест", "cafe", "c--rust",
                                                 "x-1", "x", "x-2", "istanbul", "emoji--here"])
    }
}
