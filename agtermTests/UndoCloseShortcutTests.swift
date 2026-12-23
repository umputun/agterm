import AppKit
import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class UndoCloseShortcutTests: XCTestCase {
    func testTextFieldAndFocusedPageKeepTheChord() {
        let webView = HtmlOverlayWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let inner = NSView()
        webView.addSubview(inner)

        XCTAssertTrue(UndoCloseShortcut.yieldsChord(to: NSTextView()))
        XCTAssertTrue(UndoCloseShortcut.yieldsChord(to: webView))
        XCTAssertTrue(UndoCloseShortcut.yieldsChord(to: inner))
    }
}
