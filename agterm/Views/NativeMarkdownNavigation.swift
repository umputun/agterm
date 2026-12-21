import AppKit
import agtermCore

/// MarkdownHistory is a native markdown page's Back and Forward list of paths and scroll positions. It holds no
/// document: moving to another one reads it again through the page's grant.
struct MarkdownHistory {
    /// Entry is one visited place: the file, the heading it was opened at, and once left, the first character the view
    /// showed, counted in the full text, with the sections open then.
    struct Entry: Equatable {
        var path: String
        var fragment: String?
        var top: Int?
        var open: Set<Int>?
    }

    /// Commit is how a shown document changes the list: a new entry dropping everything forward, the current entry
    /// read again, or a move to another entry.
    enum Commit: Equatable {
        case push, replace, move(Int)
    }

    private(set) var entries: [Entry] = []
    private(set) var index = -1

    var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index + 1 < entries.count }

    /// remember records where the view stands on the current entry before it leaves.
    mutating func remember(top: Int, open: Set<Int>) {
        guard entries.indices.contains(index) else { return }
        entries[index].top = top
        entries[index].open = open
    }

    mutating func commit(_ entry: Entry, _ commit: Commit) {
        switch commit {
        case .push:
            entries = Array(entries.prefix(index + 1)) + [entry]
            index = entries.count - 1
        case .replace:
            guard entries.indices.contains(index) else { return self.commit(entry, .push) }
            entries[index] = entry
        case .move(let to):
            guard entries.indices.contains(to) else { return }
            index = to
        }
    }
}

/// MarkdownDocumentRead is the one read every native markdown load goes through, first load, link, reload and history
/// move alike. With a grant it judges the file before reading it: here with symlinks resolved, or for a page shown for
/// another Mac lexically, that Mac judging it again when it serves the bytes.
enum MarkdownDocumentRead {
    typealias Failure = MarkdownPageSource.Failure

    @MainActor
    static func document(_ path: String, grant: MarkdownLinkGrant?, replica: HtmlReplicaLink?,
                         revision: HtmlReplicaRevision) async -> Result<NativeTextDocument, Failure> {
        let links = grant != nil
        if let replica {
            if let grant, MarkdownPage.lexicalPath(path, folder: grant.root) == nil {
                return .failure(Failure(description: MarkdownFile.Failure.unreadable(path).description))
            }
            return await remote(path, replica: replica, revision: revision, links: links)
        }
        return await Task.detached(priority: .userInitiated) {
            var file = path
            if let grant {
                guard let judged = MarkdownPage.linkedDocument(path, grant: grant) else {
                    return .failure(Failure(description: MarkdownFile.Failure.unreadable(path).description))
                }
                file = judged
            }
            return MarkdownProbe.read(path: file).map { markdown in
                let parsed = NativeMarkdown.parse(markdown)
                let references = MarkdownPage.imageReferences(sources: parsed.sources, folder: MarkdownProbe.folder(of: file))
                return NativeTextDocument(markdown: parsed, embedding: MarkdownProbe.embed(references), links: links)
            }.mapError { Failure(description: $0.description) }
        }.value
    }

    // the file and its pictures come from the other Mac, the bytes judged here as a local file's would be
    @MainActor
    private static func remote(_ path: String, replica: HtmlReplicaLink, revision: HtmlReplicaRevision,
                               links: Bool) async -> Result<NativeTextDocument, Failure> {
        let local = (MarkdownFile.Failure.tooLarge(path).description, MarkdownFile.Failure.unreadable(path).description)
        let data: Data
        switch await replica.read(path, revision: revision, limit: MarkdownPage.maxBytes, local: local) {
        case .failure(let failure): return .failure(Failure(description: failure.message))
        case .success(let read): data = read
        }
        let folder = MarkdownProbe.folder(of: path)
        guard let (parsed, images) = await Task.detached(priority: .userInitiated, operation: { () -> (NativeMarkdown.Parsed, [MarkdownPage.Image])? in
            guard let markdown = String(data: data, encoding: .utf8) else { return nil }
            let parsed = NativeMarkdown.parse(markdown)
            return (parsed, MarkdownPage.remoteImageReferences(sources: parsed.sources, folder: folder))
        }).value else {
            return .failure(Failure(description: MarkdownFile.Failure.notText(path).description))
        }
        var embedding = MarkdownEmbedding()
        for image in images {
            guard !Task.isCancelled else { return .failure(cancelled) }
            guard let room = embedding.room(for: image) else { continue }
            guard let bytes = try? await replica.read(image.path, revision: revision, limit: room, local: ("", "")).get() else {
                embedding.add(image, nil)
                continue
            }
            let probed = await Task.detached(priority: .userInitiated) { try? ImageProbe.probe(bytes, path: image.path).get() }.value
            embedding.add(image, probed.map { ($0, bytes) })
        }
        guard !Task.isCancelled else { return .failure(cancelled) }
        let pictures = embedding
        return await Task.detached(priority: .userInitiated) {
            .success(NativeTextDocument(markdown: parsed, embedding: pictures, links: links))
        }.value
    }

    // a read for a visit the page left; the page drops its result unseen
    private static let cancelled = Failure(description: "cancelled")
}

/// BrowserPrompt asks before a page hands a web address to the browser: one question at a time, Cancel the default,
/// and an answer that arrives after the question was dismissed opens nothing.
@MainActor
final class BrowserPrompt {
    private let browser: any HtmlBrowser
    private var token: UUID?
    private var dismiss: (() -> Void)?

    init(browser: any HtmlBrowser) {
        self.browser = browser
    }

    func ask(_ url: URL, over view: NSView) {
        guard token == nil else { return }
        let asked = UUID()
        token = asked
        let dismiss = browser.confirm(url, over: view) { [weak self] approved in
            guard let self, token == asked else { return }
            token = nil
            self.dismiss = nil
            if approved { _ = browser.open(url) }
        }
        guard token == asked else { return }
        guard let dismiss else {
            token = nil
            return
        }
        self.dismiss = dismiss
    }

    func end() {
        let dismiss = dismiss
        token = nil
        self.dismiss = nil
        dismiss?()
    }
}
