import AppKit
import WebKit
import XCTest
@testable import agterm

@MainActor
final class KeyboardMonitorTests: XCTestCase {
    func testTextFieldAndFocusedPageKeepTheChord() {
        let webView = HtmlOverlayWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let inner = NSView()
        webView.addSubview(inner)

        XCTAssertTrue(KeyboardMonitor.yieldsUndo(to: NSTextView()))
        XCTAssertTrue(KeyboardMonitor.yieldsUndo(to: webView))
        XCTAssertTrue(KeyboardMonitor.yieldsUndo(to: inner))
    }
}
