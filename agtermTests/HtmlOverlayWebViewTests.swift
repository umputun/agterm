import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class HtmlOverlayWebViewTests: HtmlPageTestCase {
    private static let code = "document.querySelector('pre code')?.textContent ?? ''"
    private static let count = "document.querySelector('.agterm-count')?.textContent ?? ''"

    private func failedViewer() async throws -> (HtmlOverlay, HtmlOverlayPage, CancelRecordingWindow) {
        let overlay = HtmlOverlay(source: .markdown(path: pages.appendingPathComponent("gone.md").path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store)
        let window = CancelRecordingWindow()
        _ = try host(page.webView, in: window)
        window.makeKeyAndOrderFront(nil)
        try await waitFor("the missing file failed") { self.current?.loadState == .failed }
        window.makeFirstResponder(page.webView)
        return (overlay, page, window)
    }

    func testAPanelPageFocusingItsOwnFieldLeavesTheKeyboardWhereItWas() async throws {
        XCTAssertTrue(HtmlOverlayWebView.canSuppressFocusRequests)
        let url = pages.appendingPathComponent("panel.html")
        try "<input id='f' autofocus>".write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true)
        store.openSidebarPanel(SidebarPanel(overlay: overlay, height: 180))
        defer { store.closeSidebarPanel() }
        let page = registry.panelPage(for: overlay, store: store)
        let terminal = FocusableView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        window.contentView?.addSubview(terminal)
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(terminal))
        try await waitForScript("document.getElementById('f') !== null", in: page.webView) { $0 == "true" }
        let script = "document.getElementById('f').focus(); document.activeElement.id"
        let focused = try await page.webView.evaluateJavaScript(script) as? String
        XCTAssertEqual(focused, "f")
        XCTAssertIdentical(window.firstResponder, terminal)
    }

    func testAFailedViewerLeavesMenuChordsToTheMenuAndClosesOnlyOnABareEscape() async throws {
        let (overlay, page, window) = try await failedViewer()
        defer { window.orderOut(nil) }
        XCTAssertTrue(page.webView.holdsFocus)
        XCTAssertFalse(window.performKeyEquivalent(with: try keyEvent("k", keyCode: 40, modifiers: .command, in: window)))
        for modifier in [NSEvent.ModifierFlags.option, .control, .shift, .command] {
            try sendKey("\u{1b}", keyCode: 53, modifiers: modifier, to: window)
        }
        XCTAssertNotNil(store.htmlOverlaySlot(overlay.id))
        try sendEscape(to: window)
        XCTAssertEqual(window.cancels, 0)
        try await waitFor("the viewer closed") { self.store.htmlOverlaySlot(overlay.id) == nil }
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
