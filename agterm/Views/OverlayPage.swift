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

    func setZoom(_ zoom: Double) {
        webView.pageZoom = zoom
    }

    func setDropsEnabled(_ enabled: Bool) {
        webView.setDropsEnabled(enabled)
    }
}
