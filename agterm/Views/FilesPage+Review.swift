import AppKit
import SwiftUI
import agtermCore

// MARK: - a folder review

extension FilesPage {
    /// Wanted is a card or a note to show once the file at `path` is on screen.
    struct Wanted {
        let path: String
        let item: NativeReviewItem.Key
        /// writes opens its text.
        var writes = false
        var takesKeys = true
    }

    /// reviewText is the page the shown file's cards and notes are drawn on.
    var reviewText: NativeTextPage? { model.text ?? model.cards }

    /// showsCopy is true while the shown file is a copy, which a change of the file itself leaves as it is.
    var showsCopy: Bool { !model.showsDiff && model.shownPath.map { review?.noted.contains($0) == true } == true }

    /// loadReview reads the review the page shows, once; false when that failed, which the page then says.
    func loadReview() async -> Bool {
        guard let reviewID = overlay.source.reviewID, review == nil else { return true }
        let shown = await ShownReview.read(reviewID, replica: replica?.review, for: nil)
        guard !closed else { return false }
        guard review == nil else { return true }
        if let shown {
            review = FolderReview(shown, id: reviewID, page: self, replica: replica?.review)
            showCards(of: nil, nil)
            markNoted()
            if shown.isReadable { return true }
        }
        store?.setHtmlLoadState(id, state: .failed, error: ReviewPageBridge.unreadable)
        return false
    }

    func cancelReview() {
        if let review {
            if review.model.editor != nil { return review.model.cancelEditor() }
            return review.model.cancel()
        }
        // with its record gone nothing can answer the review, and only its page is left
        if overlay.source.reviewID.flatMap(ReviewRegistry.shared.entry) == nil { store?.closeHtmlOverlay(id) }
    }

    // MARK: Versions

    /// copyRequest asks for the version of a file to show and note, nil for one that only has a message.
    func copyRequest(_ wanted: Showing) -> FolderRequest? {
        guard let review, wanted.isNoted || refusal(wanted.path) == nil else { return nil }
        return review.versions.request(wanted.path)
    }

    /// showCopy shows what `copyRequest` was answered; false for the answer to another request. `compared` is a file
    /// the Diff switch is on for, which has no lines to compare.
    func showCopy(_ answer: FolderAnswer, _ wanted: Showing, _ compared: FolderAnswer.File?) -> Bool {
        guard let review else { return false }
        let file = root + "/" + wanted.path
        switch answer {
        case .copied where review.versions.isOvertaken, .failed(PageServeFrame.cancelled):
            showing = nil
            openTarget()
        case .copied(let copied):
            review.versions.take(copied)
            stamp = compared?.stamp ?? copied.stamp
            showing = wanted
            show(wanted.path, Found(file: file, changes: compared?.changes, copied: copied, problem: copied.file.problem))
        case .failed(let message) where !wanted.showsDiff || compared != nil:
            stamp = nil
            showing = wanted
            show(wanted.path, Found(file: file, problem: message))
        default: return false
        }
        return true
    }

    /// source is where the page of `file` reads: a picture's or a PDF's is the copy itself, whose text no page swaps.
    static func source(_ file: String, _ copied: FolderAnswer.Copied?) -> HtmlSource {
        let source = HtmlSource.viewing(file)
        guard let copied, ![.text, .markdown].contains(source.viewer) else { return source }
        return .viewing(copied.file.content)
    }

    /// reshow gives the page on screen another version of its file, which keeps its place in it.
    func reshow(_ copied: FolderAnswer.Copied) {
        guard let review, let path = model.shownPath else { return }
        guard let place = model.text?.review?.place else { return review.painted(copied, of: path) }
        let version = copied.file.version, isNew = place.copied?.file.version != version || place.read.map { $0.file.version != version } == true
        place.copied = copied
        if isNew || review.versions.shown?.path == path && review.versions.shown?.version != version { return preview?.reload(at: stamp) ?? () }
        // back from its changes the page is not painted again, and the review may have changed meanwhile
        guard place.read != nil else { return }
        review.painted(copied, of: path)
        model.text?.review?.changed()
    }

    /// rereads has the shown file asked for again.
    func rereads() {
        showing = nil
        preview?.keepText()
    }

    /// followPick goes on with what waited for a note to be settled.
    func followPick() {
        openTarget()
        list()
    }

    /// markNoted follows the notes and cards: their counts in the tree, and whether the shown file is a copy.
    func markNoted() {
        guard let review else { return }
        let notes = review.model.draft.notes.reduce(into: [String: Int]()) { counts, note in note.anchor.path.map { counts[$0, default: 0] += 1 } }
        if notes != model.notes { model.notes = notes }
        model.isWriting = review.model.editor != nil
        if let showing, showing.path == model.shownPath, showing.isNoted != review.noted.contains(showing.path) { openTarget() }
    }

    // MARK: Cards above a file

    /// showCards puts the cards and notes of a file without a text page above it, where their lists open from too.
    func showCards(of path: String?, _ copied: FolderAnswer.Copied?) {
        let held = model.cards?.holdsFocus == true
        closeCards()
        guard let review, model.text == nil, let store else { return held ? focusFile() : () }
        let place = FolderReviewPlace(review, path: path, part: .cards, copied: copied)
        place.listRoom = { [weak filesView] in filesView?.bounds.height ?? 0 }
        let page = HtmlOverlayRegistry.shared.cardsPage(place, store: store, files: self)
        wire(page)
        page.setOnScreen(onScreen)
        page.setDropsEnabled(dropsEnabled)
        page.textView.takesPointer = model.takesPointer
        model.cards = page
        filesView.setCards(page.textView)
        if held { focusFile() }
    }

    func closeCards() {
        guard let page = model.cards else { return }
        if page.holdsFocus { focusTree() }
        model.cards = nil
        filesView.setCards(nil)
        page.close()
    }

    // MARK: Jumps

    /// show brings the file of a card or a note on screen, and then the item.
    func show(_ wanted: Wanted) {
        self.wanted = wanted
        if model.showsDiff { setDiff(false) }
        jumps += 1
        Task { [weak self] in
            let refusal = await self?.go(to: wanted.path, byUser: wanted.takesKeys)
            self?.jumps -= 1
            guard let self, let refusal, refusal != OverlayHtmlError.folderMoved else { return }
            self.wanted = nil
            model.refusal = refusal
        }
    }

    /// showWanted makes the item asked for current once its file is on screen.
    func showWanted() {
        guard let wanted, wanted.path == model.shownPath, let review = reviewText?.review else { return }
        self.wanted = nil
        review.go(to: wanted.item, writes: wanted.writes, takesKeys: wanted.takesKeys)
    }

    /// focusFile gives the keys to the shown file, or to the cards above it when one of them is current.
    func focusFile() {
        guard let window = filesView.window, !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return }
        let onCard = model.cards?.review.map { $0.stop != nil && $0.stopIsInView } == true
        let page: (any OverlayPage)? = onCard ? model.cards : shown
        window.makeFirstResponder(page?.focusView ?? filesView)
    }

    // MARK: Keys

    // the keys that ask first confirm on their second press, and any other key takes the question back
    private static func asks(_ event: NSEvent) -> Bool { ["q", "Q"].contains(event.characters) }

    func disarm(_ event: NSEvent) {
        if !Self.asks(event), !HtmlOverlayWebView.cancels(event) { review?.model.disarm() }
    }

    /// reviewKey takes a review's letters while the tree or a picture has the keys.
    func reviewKey(_ event: NSEvent) -> Bool {
        guard let review = reviewText?.review, event.modifierFlags.isDisjoint(with: [.command, .control, .option]), event.specialKey == nil,
              let key = event.characters, key != " " else { return false }
        if Self.asks(event), event.isARepeat { return true }
        return review.key(event)
    }
}

/// FolderReviewedPage is a folder review on its Files page.
@MainActor
struct FolderReviewedPage: ReviewedPage {
    let page: FilesPage

    private var text: NativeTextPage? { page.reviewText }
    var status: ReviewStatus { text?.bar.review ?? ReviewStatus() }
    var replica: ReviewReplica? { page.replica?.review }
    var isWriting: Bool { page.review?.model.editor != nil }
    var accent: Color { page.model.accent }
    var diffBar: NativeTextBarModel? { nil }

    func stepBack() { if text?.stepBack() != true { cancel() } }
    func cancel() { page.cancelReview() }
    func later() { page.review?.model.later() }
    func submit() {
        text?.review?.submit()
        // a question still open can have opened its editor
        if isWriting { text?.taken?() }
    }
    func saveAgain() { text?.review?.saveAgain() }
    func toggleList(_ list: NativeTextBarModel.List) { text?.toggleList(list) }
    func toggleNotes() { text?.review?.toggleNotes() }
    func writeFileNote() {
        text?.taken?()
        text?.review?.writeFileNote()
    }
}

/// FilesCards holds the cards above a file. Their open list goes past the cards' own height, which the text under it
/// would otherwise cut off and take the clicks of.
@MainActor
final class FilesCards: NSView {
    private let text: NativeTextView

    init(_ text: NativeTextView) {
        self.text = text
        super.init(frame: .zero)
        text.clipsToBounds = false
        addSubview(text)
    }

    required init?(coder: NSCoder) { nil }

    /// height is what the cards need at `width`, nothing without any.
    func height(at width: CGFloat) -> CGFloat {
        let inset = text.body.textContainerInset, cards = text.cards?.height(at: width - 2 * inset.width) ?? 0
        return cards == 0 ? 0 : cards + 2 * inset.height
    }

    override func layout() {
        super.layout()
        text.frame = bounds
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let list = text.list, !list.isHidden, let superview, let found = list.hitTest(text.convert(point, from: superview)) { return found }
        return super.hitTest(point)
    }
}
