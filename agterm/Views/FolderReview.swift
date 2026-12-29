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
    let versions: ReviewVersions
    private weak var page: FilesPage?
    /// notesHidden leaves the cards and notes out of every file.
    var notesHidden = false
    private var ranks: (paths: Set<String>, order: [String]) = ([], [])
    private var wasHeld = false
    private var closed = false

    init(_ shown: ShownReview, id: UUID, page: FilesPage, replica: ReviewReplica?) {
        self.id = id
        self.page = page
        source = shown.source
        model = ReviewModel(shown.source.review, in: shown.holder)
        versions = ReviewVersions(model, in: shown.holder, ask: page.ask)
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
        versions.close()
        ReviewRegistry.shared.removeScreen(self, of: id)
    }

    /// leave closes the open editor, if there is one, with what is typed kept; false when the draft refused it.
    func leave() -> Bool { page?.reviewText?.review?.leave() ?? model.leave() }

    /// noted are the files with a card or a note, each shown in the version it was made on.
    var noted: Set<String> { model.draft.paths(in: source.review) }

    /// changed follows a change of the model, or an editor opened on it.
    func changed() {
        guard !closed, let page else { return }
        page.reviewText?.review?.changed()
        page.markNoted()
        versions.report()
        let isFree = wasHeld && !versions.isHeld
        wasHeld = versions.isHeld
        if isFree { page.followPick() }
    }

    /// painted follows the text of `copied` reaching the screen.
    func painted(_ copied: FolderAnswer.Copied, of path: String) {
        versions.painted(copied, of: path)
        Task { [weak page] in page?.showWanted() }
    }

    /// missed asks for the shown file again, whose newer text came while a note on the older one was open.
    func missed() { page?.rereads() }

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
        guard let shown = review.versions.shown, shown.path == path, shown.version != document.copied?.file.version, review.versions.isHeld else { return false }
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
            let isMarkdown = HtmlSource.viewing(path).viewer == .markdown, pictures = isMarkdown ? await TextPageReads.pictures(beside: content, link: link, revision: revision) : [:]
            // a later read of a newer version can end first
            guard copied.file.version == self.copied?.file.version else { return text }
            self.read = copied
            let source = self.review.source
            page?.review?.source = ReviewSource(review: source.review, text: shown, content: .document(shown, blocks: isMarkdown),
                                                pictures: ReviewPictures(document: pictures, cards: source.pictures.cards))
            return text
        }, log: LogFollower.fileReader)
    }
}
