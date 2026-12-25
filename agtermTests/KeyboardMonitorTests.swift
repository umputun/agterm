import AppKit
import WebKit
import XCTest
@testable import agterm

@MainActor
final class KeyboardMonitorTests: XCTestCase {
    func testFocusRecognizesEditorsAndNestedPageResponders() {
        let webView = HtmlOverlayWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let inner = NSView()
        webView.addSubview(inner)

        XCTAssertEqual(KeyboardMonitor.focus(of: NSTextView()), .textEditor)
        XCTAssertEqual(KeyboardMonitor.focus(of: webView), .page)
        XCTAssertEqual(KeyboardMonitor.focus(of: inner), .page)
    }
}
