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
