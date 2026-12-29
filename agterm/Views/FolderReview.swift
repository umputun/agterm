import AppKit
import SwiftUI
import agtermCore

/// FolderReview is a review of a whole folder on its Files page: one set of cards and notes over every file shown there.
/// The text page of the shown file draws the ones about it.
@MainActor
final class FolderReview {
    let id: UUID
    let source: ReviewSource
    let model: ReviewModel
    private let holder: any ReviewHolder
    private weak var page: FilesPage?
    /// notesHidden leaves the cards and notes out of every file.
    var notesHidden = false
    /// current is the version of the shown file its page has, or reads now.
    private(set) var current: FolderAnswer.Copied?
    /// parked is the version of the file whose changes stand in its place.
    var parked: Int? { didSet { if parked != oldValue { report() } } }
    /// told is the last reading the owner of the files heard of.
    private var told: ReviewReading?
    /// asked is the number of the reading the last request for a file went with.
    private var asked = 0
    private var ranks: (paths: Set<String>, order: [String]) = ([], [])
    private var wasHeld = false
    private var closed = false

    init(_ shown: ShownReview, id: UUID, page: FilesPage, replica: ReviewReplica?) {
        self.id = id
        self.page = page
        source = shown.source
        holder = shown.holder
        model = ReviewModel(shown.source.review, in: shown.holder)
        model.onChange = { [weak self] in self?.changed() }
        model.onEditorClosed = { [weak self] in
            self?.page?.reviewText?.review?.editorClosed($0)
            self?.changed()
        }
        model.onEnd = { [weak page] exit, done in
            guard let replica else { return done(page?.store?.closeReview(id, exit)) }
            Task { done(await replica.exit(exit)) }
        }
        model.onLeave = { [weak page] in page.map { $0.store?.closeHtmlOverlay($0.id) } }
        if let replica {
            replica.saveScreen = { [weak self] in self?.model.handOver() }
        } else {
            ReviewRegistry.shared.setScreen(self, of: id)
        }
    }

    func close() {
        guard !closed else { return }
        if !model.close() { ReviewRegistry.shared.noteLoss(id) }
        closed = true
        ReviewRegistry.shared.removeScreen(self, of: id)
    }

    /// isHeld is true while the text on screen has to stay: a note on it is being written, on its way, or came back refused.
    var isHeld: Bool { model.editor != nil || model.isSaving || !holder.returned.isEmpty }

    /// leave closes the open editor, if there is one, with what is typed kept; false when the draft refused it.
    func leave() -> Bool { page?.reviewText?.review?.leave() ?? model.leave() }

    /// settle waits until the owner answered every note sent; false while one still holds the file on screen.
    func settle() async -> Bool {
        await (holder as? ReviewReplica)?.settled()
        return !isHeld
    }

    /// noted are the files with a card or a note, each shown in the version it was made on.
    var noted: Set<String> { model.draft.paths(in: source.review) }

    /// changed follows a change of the model, or an editor opened on it.
    func changed() {
        guard !closed, let page else { return }
        page.reviewText?.review?.changed()
        page.markNoted()
        report()
        let isFree = wasHeld && !isHeld
        wasHeld = isHeld
        if isFree { page.followPick() }
    }

    // MARK: Versions

    /// shownFile is the file whose text is on screen, with the version its notes are made on.
    var shownFile: ReviewShownFile? { holder.file }

    /// request asks for the version of the file at `path` to show.
    func request(_ path: String) -> FolderRequest {
        let reading = reading()
        asked = reading.number
        return .copy(path: path, reading)
    }

    /// isOvertaken is true once the owner heard of a later reading than the last request's, which can have cost the page the
    /// version it was answered with.
    var isOvertaken: Bool { told?.number != asked }

    private func reading() -> ReviewReading {
        let reading = needs(number: (told?.number ?? 0) + 1)
        told = reading
        return reading
    }

    /// take follows the version the owner sent, which it keeps for this page from then on.
    func take(_ copied: FolderAnswer.Copied) {
        current = copied
        told = told.map { ReviewReading(number: $0.number, kept: $0.kept.union([copied.file.version]), pending: $0.pending, editing: $0.editing) }
        if var file = holder.file, file.version == copied.file.version {
            file.refusal = copied.refusal
            setFile(file)
        }
    }

    // a refusal of the file that leaves says nothing about the next one
    private func setFile(_ file: ReviewShownFile?) {
        let refusal = holder.file?.refusal
        holder.file = file
        if let refusal, refusal != file?.refusal { model.retract(refusal) }
    }

    /// painted follows the text of `copied` reaching the screen.
    func painted(_ copied: FolderAnswer.Copied, of path: String) {
        if holder.file?.path != path || holder.file?.version != copied.file.version {
            setFile(ReviewShownFile(path: path, version: copied.file.version, refusal: copied.refusal))
        }
        report()
        Task { [weak page] in page?.showWanted() }
    }

    /// fileGone follows the shown file leaving the screen.
    func fileGone() {
        current = nil
        setFile(nil)
    }

    /// missed asks for the shown file again, whose newer text came while a note on the older one was open.
    func missed() { page?.rereads() }

    private func needs(number: Int) -> ReviewReading {
        var editing: Int?
        if case .note(let anchor) = model.editor?.target, let file = holder.file, file.path == anchor.path { editing = file.version }
        return ReviewReading(number: number, kept: Set([current?.file.version, holder.file?.version, parked].compactMap(\.self)),
                             pending: (holder as? ReviewReplica)?.versions ?? [], editing: editing)
    }

    // a read under way is dropped by the owner for a later reading, and asked for again
    private func report() {
        guard !closed, let page, let told, needs(number: told.number) != told else { return }
        let reading = reading()
        Task { [weak self, ask = page.ask] in
            guard case .kept(let refusal?) = await ask(.keeps(reading)), let self, holder.file?.version == reading.editing else { return }
            holder.file?.refusal = refusal
            model.report(refusal)
        }
    }

    /// canWrite is whether a note can go on `anchor` now, and says why it cannot when the user has to know.
    func canWrite(_ anchor: ReviewAnchor) -> Bool {
        guard let file = holder.file, file.path == anchor.path else { return false }
        guard let refusal = file.refusal else { return true }
        model.report(refusal)
        return false
    }

    /// cardsDrawn follows the cards above a file without lines, which take the room they need.
    func cardsDrawn() { page?.filesView.needsLayout = true }

    /// focusFile gives the keys to the shown file, or to the card above it they go through.
    func focusFile() { page?.focusFile() }

    // MARK: Order

    // more than the lines of any file
    private static let span = 1e8

    /// position orders places as the files follow each other in the tree, `line` being where one is in its file.
    func position(in path: String?, line: Double) -> Double {
        guard let path else { return line }
        let paths = noted
        if paths != ranks.paths { ranks = (paths, paths.sorted(by: FileTree.precedes)) }
        let rank = ranks.order.firstIndex { $0 == path || FileTree.precedes(path, $0) } ?? ranks.order.count
        // a file without notes comes between its neighbours
        return Double(rank) * Self.span + (paths.contains(path) ? 0 : -Self.span / 2) + line
    }

    /// first is the first card, in the order of the tree.
    var first: ReviewCard? {
        source.review.cards.min { position(in: $0.anchor.path, line: Double($0.anchor.lines?.first ?? -1)) < position(in: $1.anchor.path, line: Double($1.anchor.lines?.first ?? -1)) }
    }

    /// jump shows the file `item` is about and makes the item current there; `writes` opens its text.
    func jump(to item: NativeReviewItem.Key, writes: Bool) {
        let anchor: ReviewAnchor? = switch item {
        case .card(let id): source.review.card(id)?.anchor
        case .note(let anchor): anchor
        }
        guard let path = anchor?.path, leave() else { return }
        page?.show(.init(path: path, item: item, writes: writes))
    }
}

extension FolderReview: ReviewScreen {
    var name: String { "this Mac" }

    func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        guard model.store() else {
            page?.reviewText?.review?.fill()
            return done(.refused(model.problem ?? "the review took no change"))
        }
        done(ReviewRegistry.shared.saveAgain(id) ? .saved : .unsaved)
    }

    func resume() {}

    func part() async { close() }
}

/// FolderReviewPlace is what one text page shows of a folder review.
@MainActor
final class FolderReviewPlace {
    /// Part is the file's text with its cards, its changes without any, or the cards alone, above what has no text.
    enum Part { case text, changes, cards }

    let review: FolderReview
    /// path is the shown file, nil with none picked.
    let path: String?
    let part: Part
    /// copied is the version to read.
    var copied: FolderAnswer.Copied?
    /// listRoom is the height an open list may take, nil for the page's own.
    var listRoom: (() -> CGFloat)?
    /// read is the version last read.
    private(set) var read: FolderAnswer.Copied?

    init(_ review: FolderReview, path: String?, part: Part, copied: FolderAnswer.Copied?) {
        self.review = review
        self.path = path
        self.part = part
        self.copied = copied
    }

    /// noted is the file the page draws the cards and notes of.
    var noted: String? { part == .changes ? nil : path }

    /// refuses drops a newer text while a note on the one on screen is not settled.
    func refuses(_ document: NativeTextDocument) -> Bool {
        guard let shown = review.shownFile, shown.path == path, shown.version != document.copied?.file.version, review.isHeld else { return false }
        review.missed()
        return true
    }

    /// reads brings `page` the text of the version to show and its pictures.
    func reads(for page: NativeTextPage, link: HtmlReplicaLink?, revision: HtmlReplicaRevision) -> TextPageReads {
        TextPageReads(text: { [weak page] in
            let copied = self.copied
            guard self.part == .text, let copied, let path = self.path else {
                self.read = copied
                return .success("")
            }
            let content = copied.file.content, reads = link.map { TextPageReads.replica(content, link: $0, revision: revision) } ?? .local(content)
            let text = await reads.text()
            guard case .success(let shown) = text else { return text.mapError { .init(message: $0.message.replacingOccurrences(of: content, with: path)) } }
            let isMarkdown = HtmlSource.viewing(path).viewer == .markdown, pictures = isMarkdown ? await Self.pictures(beside: content, link: link, revision: revision) : [:]
            // a later read of a newer version can end first
            guard copied.file.version == self.copied?.file.version else { return text }
            self.read = copied
            let source = self.review.source
            page?.review?.source = ReviewSource(review: source.review, text: shown, content: .document(shown, blocks: isMarkdown),
                                                pictures: ReviewPictures(document: pictures, cards: source.pictures.cards))
            return text
        }, log: LogFollower.fileReader)
    }

    private static func pictures(beside content: String, link: HtmlReplicaLink?, revision: HtmlReplicaRevision) async -> [String: Data] {
        let path = ReviewFiles.pictures(beside: content)
        let data: Data? = if let link {
            try? await link.read(path, revision: revision, limit: 2 * MarkdownPage.maxImageBytes, local: ("", "")).get()
        } else {
            await Task.detached { try? Data(contentsOf: URL(fileURLWithPath: path)) }.value
        }
        return data.flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }
}
