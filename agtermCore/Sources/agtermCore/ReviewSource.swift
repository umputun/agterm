import Foundation

/// ReviewOpenRequest is what `review open` asks for, its files named by absolute path.
public struct ReviewOpenRequest: Codable, Equatable, Sendable {
    public var kind: ReviewKind
    /// file is the reviewed document or folder, or the patch of a diff.
    public var file: String
    /// path names the document in the answer; a diff's is the git command that made it.
    public var path: String
    public var title: String?
    /// cards is the file with the agent's cards.
    public var cards: String?
    /// fit sizes the panel to the review's content.
    public var fit: Bool?
    public var tag: String?

    public init(kind: ReviewKind, file: String, path: String, title: String? = nil, cards: String? = nil, fit: Bool? = nil,
                tag: String? = nil) {
        self.kind = kind
        self.file = file
        self.path = path
        self.title = title
        self.cards = cards
        self.fit = fit
        self.tag = tag
    }
}

/// ReviewOpenError says why a review did not open.
public struct ReviewOpenError: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) { self.message = message }
}

/// ReviewPictures are the pictures a review shows, copied when it opened, by the reference that names each: the reviewed
/// markdown's own, and its cards'.
public struct ReviewPictures: Codable, Equatable, Sendable {
    public var document: [String: Data] = [:]
    public var cards: [String: Data] = [:]

    public init(document: [String: Data] = [:], cards: [String: Data] = [:]) {
        self.document = document
        self.cards = cards
    }
}

/// ReviewSource is a review read from its files, ready to open.
public struct ReviewSource: Sendable {
    /// maxPatchBytes caps a stored patch; what a screen shows of it stays under `TextPage.maxBytes`.
    static let maxPatchBytes = 32 << 20

    public let review: Review
    public let text: String
    public let content: ReviewContent
    public let pictures: ReviewPictures
    public let fit: Bool
    /// files are the versions of a folder's files, on the machine that keeps the review.
    var files: ReviewFiles? { if case .folder(let files) = content { files } else { nil } }

    public init(review: Review, text: String, content: ReviewContent, pictures: ReviewPictures = ReviewPictures(), fit: Bool = false) {
        self.review = review
        self.text = text
        self.content = content
        self.pictures = pictures
        self.fit = fit
    }

    /// wholeFits says whether a patch with its cards is small enough to show with whole files.
    public var wholeFits: Bool {
        guard case .patch = content else { return false }
        return text.utf8.count + review.cards.reduce(0) { $0 + $1.text.utf8.count } <= TextPage.maxBytes
    }

    /// content reads `text` as `review` shows it.
    static func content(_ text: String, of review: Review) -> ReviewContent {
        switch review.kind {
        case .diff: return .patch(ReviewPatch(text))
        case .html: return .document(text, blocks: true)
        case .folder: return .folder(nil)
        case .document: return .document(text, blocks: MarkdownPage.isMarkdown(review.path))
        }
    }

    /// read loads every file `request` names once, so the review keeps the text its notes are written for. A folder's
    /// files are copied into `directory`, where the reviews are kept.
    public static func read(_ request: ReviewOpenRequest, in directory: URL? = nil) throws -> ReviewSource {
        if request.kind == .folder { return try readFolder(request, in: directory) }
        let limit = request.kind == .diff ? maxPatchBytes : TextPage.maxBytes
        let data = try file(request.file, maxBytes: limit, what: request.kind == .diff ? "the diff" : request.path)
        let text: String
        if request.kind == .diff {
            text = ReviewPatch.cleaned(data)
        } else if let valid = TextPage.validate(data) {
            text = valid
        } else {
            throw ReviewOpenError(message: "\(request.path) is not a UTF-8 text file")
        }
        let named = request.kind == .diff ? Review.diffTitle : URL(fileURLWithPath: request.path).lastPathComponent
        let draft = Review(title: request.title ?? named, path: request.path, kind: request.kind)
        let content = content(text, of: draft)
        if case .patch(let patch) = content, patch.files.isEmpty { throw ReviewOpenError(message: "no changes to review") }
        var cards: [ReviewCard] = []
        var pictures = ReviewPictures()
        if let path = request.cards {
            do {
                cards = try ReviewCards.parse(file(path, maxBytes: ReviewCards.maxBytes, what: "the cards file"), content: content)
            } catch let error as ReviewCardsError {
                throw ReviewOpenError(message: error.message)
            }
            pictures.cards = try cardPictures(cards, folder: folder(of: path))
        }
        if case .patch(let patch) = content {
            let shown = patch.view(around: cards.map(\.anchor)).utf8.count + cards.reduce(0) { $0 + $1.text.utf8.count }
            guard shown <= TextPage.maxBytes else {
                throw ReviewOpenError(message: "the diff is too large to show (over \(TextPage.maxBytes >> 20) MB): name the paths to review")
            }
        }
        if request.kind == .document, MarkdownPage.isMarkdown(request.path) { pictures.document = documentPictures(text, folder: folder(of: request.file)) }
        let review = Review(id: draft.id, title: draft.title, path: draft.path, kind: draft.kind, cards: cards, tag: request.tag)
        return ReviewSource(review: review, text: text, content: content, pictures: pictures, fit: request.fit ?? false)
    }

    private static func folder(of path: String) -> String { URL(fileURLWithPath: path).deletingLastPathComponent().path }

    private static func file(_ path: String, maxBytes: Int, what: String) throws -> Data {
        guard path.hasPrefix("/") else { throw ReviewOpenError(message: "\(what) must be named by an absolute path") }
        switch BoundedFile.read(path: path, maxBytes: maxBytes) {
        case .success(let data): return data
        case .failure(.tooLarge):
            let limit = maxBytes >= 1 << 20 ? "\(maxBytes >> 20) MB" : "\(maxBytes >> 10) KB"
            throw ReviewOpenError(message: "\(what) is over \(limit)")
        case .failure: throw ReviewOpenError(message: "cannot read \(what)")
        }
    }

    // a document's own unreadable picture shows as its text, as in the markdown viewer
    private static func documentPictures(_ text: String, folder: String) -> [String: Data] {
        pictures(MarkdownPage.imageReferences(in: MarkdownPage.frontmatter(text).body, folder: folder))
    }

    private static func pictures(_ images: [MarkdownPage.Image]) -> [String: Data] {
        var found: [String: Data] = [:]
        var budget = MarkdownPage.maxImageBytes
        for image in images.prefix(MarkdownPage.maxImages) {
            guard let data = picture(image.path, maxBytes: budget) else { continue }
            budget -= data.count
            found[image.reference] = data
        }
        return found
    }

    /// cardPictures copies each picture a card shows. Its images must be local pictures; a link to one shows it too, and
    /// any other link stays words.
    private static func cardPictures(_ cards: [ReviewCard], folder: String) throws -> [String: Data] {
        var found: [String: Data] = [:]
        var budget = MarkdownPage.maxImageBytes
        for card in cards {
            for text in [card.text] + card.options.flatMap({ [$0.label, $0.description] }) {
                let images = MarkdownPage.imageSources(in: text).map { (written: $0, isLink: false) }
                let links = ReviewCard.links(in: text).filter { !$0.isImage }.map { (written: $0.target, isLink: true) }
                for (written, isLink) in images + links {
                    let reference = written.removingPercentEncoding ?? written
                    guard found[reference] == nil else { continue }
                    guard let path = MarkdownPage.localPath(reference, folder: folder), let data = picture(path, maxBytes: budget) else {
                        if isLink { continue }
                        throw ReviewOpenError(message: "\(card.id): cannot show \(reference): "
                            + "a card's picture is a PNG, JPEG, GIF or WebP inside the folder of the cards file")
                    }
                    budget -= data.count
                    found[reference] = data
                }
            }
        }
        return found
    }

    private static func picture(_ path: String, maxBytes: Int) -> Data? {
        guard case .success(let data) = BoundedFile.read(path: path, maxBytes: maxBytes), ImagePage.mimeType(sniffing: data) != nil,
              let pixels = ImageHeader.pixels(data), ImagePage.allowsPixels(width: pixels.width, height: pixels.height) else { return nil }
        return data
    }
}

// MARK: - a folder

extension ReviewSource {
    /// discard removes what was copied for a review that is not opened.
    public func discard() { files?.discard() }

    #if os(iOS)
    private static func readFolder(_: ReviewOpenRequest, in _: URL?) throws -> ReviewSource { throw ReviewOpenError(message: "no folders here") }
    #else
    /// pictures are those the markdown `text` of `file`, in the folder at `root`, shows from anywhere in it.
    static func pictures(of text: String, _ file: String, root: String) -> [String: Data] {
        pictures(MarkdownPage.folderImageReferences(sources: MarkdownPage.imageSources(in: MarkdownPage.frontmatter(text).body), document: file, root: root))
    }

    /// readFolder reads no file but those the cards are about, each copied and then checked for the card's lines.
    private static func readFolder(_ request: ReviewOpenRequest, in directory: URL?) throws -> ReviewSource {
        let root = request.file
        guard root.hasPrefix("/") else { throw ReviewOpenError(message: "the folder must be named by an absolute path") }
        if let refusal = FileTreeReader.refusal(for: root) { throw ReviewOpenError(message: refusal) }
        let id = UUID(), files = ReviewFiles(directory: ReviewFiles.directory(of: id, in: directory))
        do {
            var cards: [ReviewCard] = [], pictures = ReviewPictures()
            if let path = request.cards {
                cards = try ReviewCards.read(file(path, maxBytes: ReviewCards.maxBytes, what: "the cards file"))
                let shown = try FileTreeReader(root: root).files(Set(cards.compactMap(\.anchor.path))).mapError { ReviewOpenError(message: $0.message) }.get()
                for card in cards {
                    guard let path = card.anchor.path, files.copy(path) == nil else { continue }
                    guard shown.contains(path) else { throw ReviewCardsError(message: "\(card.id): \(ReviewFiles.notShown(path))") }
                    let reader = UUID()
                    defer { files.finish(reader) }
                    switch files.copy(path, from: root, by: reader) {
                    case .success(let file): if let full = files.adopt(file.version, of: path) { throw ReviewCardsError(message: "\(card.id): \(full)") }
                    case .failure(let error): throw ReviewCardsError(message: "\(card.id): \(error.message)")
                    }
                }
                try ReviewCards.check(cards, in: .folder(files))
                pictures.cards = try cardPictures(cards, folder: folder(of: path))
            }
            let review = Review(id: id, title: request.title ?? URL(fileURLWithPath: root).lastPathComponent, path: root, kind: .folder,
                                cards: cards, tag: request.tag)
            return ReviewSource(review: review, text: "", content: .folder(files), pictures: pictures)
        } catch {
            files.discard()
            throw (error as? ReviewCardsError).map { ReviewOpenError(message: $0.message) } ?? error
        }
    }
    #endif
}
