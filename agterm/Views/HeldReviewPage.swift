import AppKit
import SwiftUI
import agtermCore

/// HeldReviewPage stands in for the page of a review agterm died opening, until a reload opens it. It can confirm a Cancel
/// without loading the document.
@MainActor
@Observable
final class HeldReviewPage: OverlayPage {
    static let reason = "agterm stopped while it was opening this review, and may stop again. Your notes are kept."

    let id: UUID
    let backgroundColor: String?
    let usesSavedStore = false
    let replica: HtmlReplicaLink?
    private(set) var overlay: HtmlOverlay
    private(set) var status = ReviewStatus()
    private(set) var accent: Color
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private let heldView = HeldReviewView()
    @ObservationIgnored private var model: ReviewModel?
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(overlay: HtmlOverlay, store: AppStore, backgroundColor: String?, theme: HtmlOverlayTheme, replica: HtmlReplicaLink?) {
        id = overlay.id
        self.overlay = overlay
        self.store = store
        self.backgroundColor = backgroundColor
        self.replica = replica
        accent = Self.accent(theme)
        heldView.onCancel = { [weak self] in self?.cancel() }
        // the page is built inside a view update, which must not write the model
        Task { [weak self] in
            self?.showReason()
            guard let review = overlay.source.reviewID, let replica, let kept = await ShownReview.notes(of: review, replica: replica.review),
                  let self, HtmlOverlayRegistry.shared.existing(id) === self else { return }
            // the keeping machine tells of lost text once, and drops a report that comes before it has given the page to this Mac
            status.problem = kept.holder.problem
            showReason()
        }
    }

    var view: NSView { heldView }
    var focusView: NSView { heldView }
    var textSteps: (any TextPageSteps)? { nil }
    var reviewed: (any ReviewedPage)? { HeldReview(page: self) }

    private static func accent(_ theme: HtmlOverlayTheme) -> Color { Color(nsColor: NativeTextTheme(theme, zoom: 1).accentColor) }

    private func showReason() { store?.setHtmlLoadState(id, state: .failed, error: Self.reason) }

    func apply(_ overlay: HtmlOverlay) {
        let reloads = overlay.reloadRevision != self.overlay.reloadRevision
        self.overlay = overlay
        guard reloads else { return }
        Task { [weak self] in
            guard let self, let store else { return }
            HtmlOverlayRegistry.shared.open(self, in: store)
        }
    }

    func cancel() {
        if let model { return model.cancel() }
        guard let review = overlay.source.reviewID else { return }
        // closing the page of a review kept here would end it unasked; one kept elsewhere stays open there
        guard reading == nil else { return replica == nil ? () : leave() }
        reading = Task { [weak self] in
            let kept = await ShownReview.notes(of: review, replica: self?.replica?.review)
            // a page opened again meanwhile has this one's id
            guard let self, !Task.isCancelled else { return }
            reading = nil
            // with its record gone nothing can answer the review, and only its page is left
            guard let kept else { return leave() }
            let model = ReviewModel(kept.review, in: kept.holder)
            model.onChange = { [weak self] in self?.showStatus() }
            model.onEnd = { [weak self] exit, done in self?.end(review, exit, done) }
            model.onLeave = { [weak self] in self?.leave() }
            self.model = model
            model.cancel()
            showStatus()
        }
    }

    private func leave() { store?.closeHtmlOverlay(id) }

    private func showStatus() {
        guard let model else { return }
        (status.alert, status.problem) = (model.alert, model.problem)
    }

    private func end(_ review: UUID, _ exit: ReviewExit, _ done: @escaping @MainActor (ReviewFailure?) -> Void) {
        Task {
            guard let kept = replica?.review else { return done(store?.closeReview(review, exit)) }
            let failure = await kept.exit(exit)
            if failure == nil { HeldReviews.shared.forget(review) }
            done(failure)
        }
    }

    func applyTheme(_ theme: HtmlOverlayTheme) { accent = Self.accent(theme) }

    func close() {
        reading?.cancel()
        model?.close()
    }

    func setOnScreen(_: Bool) {}
    func setDropsEnabled(_: Bool) {}
    func setZoom(_: Double) {}
    func focusSearch() {}
    func navigate(_: HtmlNavigation) -> String? { OverlayHtmlError.notRealized }
    func copyLink() {}
    func retryClose(in _: any HtmlPageSink) {}
}

/// HeldReview can only cancel; everything else needs the open review.
@MainActor
private struct HeldReview: ReviewedPage {
    let page: HeldReviewPage

    var accent: Color { page.accent }
    var status: ReviewStatus { page.status }
    var replica: ReviewReplica? { page.replica?.review }
    var isWriting: Bool { false }
    var diffBar: NativeTextBarModel? { nil }

    func stepBack() { page.cancel() }
    func cancel() { page.cancel() }
    func later() {}
    func submit() {}
    func saveAgain() {}
    func toggleList(_: NativeTextBarModel.List) {}
    func toggleNotes() {}
    func writeFileNote() {}
}

/// HeldReviewView takes the keyboard in place of the review, so Esc cancels it as it does there.
private final class HeldReviewView: NSView, OverlayPageView {
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) { _ = takesCancel(event) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        window?.firstResponder === self && takesCancel(event) || super.performKeyEquivalent(with: event)
    }

    // left to the window, it takes a full-screen window out of full screen
    override func cancelOperation(_: Any?) {}

    private func takesCancel(_ event: NSEvent) -> Bool {
        guard HtmlOverlayWebView.cancels(event, hidden: true) else { return false }
        // a key held down would answer the question it asked
        if !event.isARepeat, !GhosttySurfaceView.paletteOwnsFocus(in: window) { onCancel?() }
        return true
    }
}
