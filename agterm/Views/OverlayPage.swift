import AppKit
import SwiftHighlight
import SwiftUI
import agtermCore

/// OverlayPage is a page the registry keeps for an overlay, whichever renderer draws it: a web page or a native text
/// page. The host mounts `view`, the keyboard goes to `focusView`, and the model reaches the page through `apply`.
@MainActor
protocol OverlayPage: AnyObject {
    var id: UUID { get }
    var overlay: HtmlOverlay { get }
    var view: NSView { get }
    var focusView: NSView { get }
    var backgroundColor: String? { get }
    /// usesSavedStore is true for a page built on the saved browser store.
    var usesSavedStore: Bool { get }
    /// nativeText is the native text page the strip's controls act on, nil for a page that has none.
    var nativeText: NativeTextPage? { get }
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
    /// toggleSearch is ⌘F on the page.
    func toggleSearch()
    func navigate(_ navigation: HtmlNavigation) -> String?
    func copyLink()
    func retryClose(in sink: any HtmlPageSink)
    /// deferFocusToAsk hands the keyboard to a pending ask or picker that owns this page's slot and returns true when it did.
    func deferFocusToAsk(in session: Session) -> Bool
    /// fieldReturn is the way back to the one-line field that has the keyboard now, nil when none has it.
    func fieldReturn() -> PageFieldReturn?
    func close()
}

/// PageFieldReturn puts the keyboard back in a field of `page` after its pane was built again.
@MainActor
struct PageFieldReturn {
    let page: UUID
    let focus: () -> Void
}

/// KeyboardReturn is what `AppActions.keepKeyboard` gives the keyboard back to.
@MainActor
final class KeyboardReturn {
    let holder: NSView
    let field: PageFieldReturn?
    /// typedPage is the page `holder` is in, when text was being typed there.
    let typedPage: UUID?

    init(to holder: NSView) {
        self.holder = holder
        field = HtmlOverlayRegistry.shared.fieldReturn(to: holder)
        typedPage = HtmlOverlayRegistry.shared.typedPage(holder)
    }
}

/// ReviewedPage is a review on a page of either renderer.
@MainActor
protocol ReviewedPage {
    /// accent is the page theme's, for the buttons that stand out.
    var accent: Color { get }
    /// status is what the strip shows; reading it is observed.
    var status: ReviewStatus { get }
    /// replica is this Mac's copy of a review another machine keeps, nil for one kept here.
    var replica: ReviewReplica? { get }
    /// isWriting is true while something on the page is open for typing. A native page leaves its lists' filters to the
    /// first responder, which a web page's never is.
    var isWriting: Bool { get }

    /// stepBack closes the innermost thing open on the page, and at last the review.
    func stepBack()
    func cancel()
    /// later takes a review over another session back to its own one.
    func later()
    func submit()
    func saveAgain()
    func toggleList(_ list: NativeTextBarModel.List)
    /// toggleNotes hides the cards and notes, or shows them again.
    func toggleNotes()
    /// writeFileNote opens the note on the whole file.
    func writeFileNote()
    /// diffBar is the bar of a natively drawn diff, nil for any other review.
    var diffBar: NativeTextBarModel? { get }
}

extension ReviewPageBridge: ReviewedPage {
    var status: ReviewStatus { strip.status }
    var isWriting: Bool { model?.editor != nil || page?.isListing == true }
    var diffBar: NativeTextBarModel? { nil }
    var accent: Color { ThemeColor(hex: strip.accent).map { Color(nsColor: $0.nsColor()) } ?? .accentColor }

    func toggleList(_ list: NativeTextBarModel.List) {
        let name = switch list {
        case .notes: "notes"
        case .questions: "questions"
        default: "parts"
        }
        showList(name)
    }
}

/// NativeReviewedPage is a review on a native text page.
@MainActor
struct NativeReviewedPage: ReviewedPage {
    let page: NativeTextPage

    var status: ReviewStatus { page.bar.review ?? ReviewStatus() }
    var replica: ReviewReplica? { page.replica?.review }
    var isWriting: Bool { page.review?.editing != nil }
    var accent: Color { page.bar.accent }
    var diffBar: NativeTextBarModel? { page.bar.whole == nil ? nil : page.bar }

    func stepBack() { _ = page.stepBack() }
    func cancel() { page.cancelReview() }
    func later() { page.review?.model.later() }
    func submit() {
        page.review?.submit()
        // a question still open can have opened its editor
        if isWriting { page.taken?() }
    }
    func saveAgain() { page.review?.saveAgain() }
    func toggleList(_ list: NativeTextBarModel.List) { page.toggleList(list) }
    func toggleNotes() { page.review?.toggleNotes() }
    func writeFileNote() {
        page.taken?()
        page.review?.writeFileNote()
    }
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

    var nativeText: NativeTextPage? { nil }

    func toggleSearch() { focusSearch() }

    func fieldReturn() -> PageFieldReturn? { nil }

    func deferFocusToAsk(in session: Session) -> Bool {
        let pane = OverlayPane.allCases.first { session.paneOverlay($0)?.html?.id == id }
        guard GhosttySurfaceView.pickOwnsFocus(in: view.window, session: session, pane: pane) else { return false }
        AskKeyCatcher.KeyCatcherView.sessionCatchers.object(forKey: session.id as NSUUID)?.grabFocus()
        return true
    }
}

/// PageFields is a page with fields of its own that `insert` may type into.
@MainActor
protocol PageFields: OverlayPage {
    /// holdsField is true when `editor` edits one of the page's own fields.
    func holdsField(_ editor: NSTextView) -> Bool
    /// isNoteEditor is true for the editor of a review's note or reply.
    func isNoteEditor(_ editor: NSTextView) -> Bool
    /// fieldShows is true when the field `editor` edits holds `text` as the model sees it.
    func fieldShows(_ text: String, in editor: NSTextView) -> Bool
}

extension NativeTextPage: PageFields {
    var nativeText: NativeTextPage? { self }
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
