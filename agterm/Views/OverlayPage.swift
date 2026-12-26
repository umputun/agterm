import AppKit
import agtermCore

/// OverlayPage is a page the registry keeps for an overlay, whichever renderer draws it: a web page or a native text
/// page. The host mounts `view`, the keyboard goes to `focusView`, and the model reaches the page through `apply`.
@MainActor
protocol OverlayPage: AnyObject {
    var id: UUID { get }
    var view: NSView { get }
    var focusView: NSView { get }
    var backgroundColor: String? { get }
    /// usesSavedStore is true for a page built on the saved browser store.
    var usesSavedStore: Bool { get }
    /// textSteps is the loaded text page a control step goes to, nil for any other page.
    var textSteps: (any TextPageSteps)? { get }
    /// reviewed is what the strip, the keys and a closing window ask of a page showing a review, nil for any other page.
    var reviewed: (any ReviewedPage)? { get }
    /// holdsFocus is true while the page or a view inside it is its window's first responder.
    var holdsFocus: Bool { get }

    func apply(_ overlay: HtmlOverlay)
    func setOnScreen(_ onScreen: Bool)
    /// setDropsEnabled keeps a page that is not on screen out of drag-destination lookup, which SwiftUI opacity does not.
    func setDropsEnabled(_ enabled: Bool)
    func applyTheme(_ theme: HtmlOverlayTheme)
    func setZoom(_ zoom: Double)
    func focusSearch()
    func navigate(_ navigation: HtmlNavigation) -> String?
    func copyLink()
    func retryClose(in sink: any HtmlPageSink)
    /// deferFocusToAsk hands the keyboard to a pending ask or picker that owns this page's slot and returns true when it did.
    func deferFocusToAsk(in session: Session) -> Bool
    func close()
}

/// ReviewedPage is a review on a page of either renderer.
@MainActor
protocol ReviewedPage {
    /// status is what the strip shows; reading it is observed.
    var status: ReviewStatus { get }
    /// replica is this Mac's copy of a review another machine keeps, nil for one kept here.
    var replica: ReviewReplica? { get }

    /// stepBack closes the innermost thing open on the page, and at last the review.
    func stepBack()
    func cancel()
    func submit()
    func saveAgain()
    func toggleList(_ list: NativeTextBarModel.List)
    /// place says where the button of `list` is across the panel.
    func place(_ list: NativeTextBarModel.List, at x: CGFloat)
}

extension ReviewPageBridge: ReviewedPage {
    var status: ReviewStatus { strip.status }

    func toggleList(_ list: NativeTextBarModel.List) { showList(list == .notes ? "notes" : "questions") }

    func place(_: NativeTextBarModel.List, at _: CGFloat) {}
}

/// NativeReviewedPage is a review on a native text page.
@MainActor
struct NativeReviewedPage: ReviewedPage {
    let page: NativeTextPage

    var status: ReviewStatus { page.bar.review ?? ReviewStatus() }
    var replica: ReviewReplica? { page.replica?.review }

    func stepBack() { _ = page.stepBack() }
    func cancel() { page.cancelReview() }
    func submit() { page.review?.submit() }
    func saveAgain() { page.review?.saveAgain() }
    func toggleList(_ list: NativeTextBarModel.List) { page.toggleList(list) }
    func place(_ list: NativeTextBarModel.List, at x: CGFloat) { page.bar.listX[list] = x }
}

/// OverlayPageView marks the view a page mounts, so a key check can tell a focused page from a terminal by walking up
/// from the first responder.
@MainActor
protocol OverlayPageView: NSView {}

extension HtmlOverlayWebView: OverlayPageView {}

extension OverlayPage {
    var holdsFocus: Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true
    }

    func deferFocusToAsk(in session: Session) -> Bool {
        let pane = OverlayPane.allCases.first { session.paneOverlay($0)?.html?.id == id }
        guard GhosttySurfaceView.pickOwnsFocus(in: view.window, session: session, pane: pane) else { return false }
        AskKeyCatcher.KeyCatcherView.sessionCatchers.object(forKey: session.id as NSUUID)?.grabFocus()
        return true
    }
}

extension HtmlOverlayPage: OverlayPage {
    var view: NSView { webView }
    var focusView: NSView { webView }
    var textSteps: (any TextPageSteps)? { textPage }
    var reviewed: (any ReviewedPage)? { reviewPage }

    func setZoom(_ zoom: Double) {
        webView.pageZoom = zoom
    }

    func setDropsEnabled(_ enabled: Bool) {
        webView.setDropsEnabled(enabled)
    }
}
