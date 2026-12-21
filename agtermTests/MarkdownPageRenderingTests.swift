import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class MarkdownPageRenderingTests: HtmlPageTestCase {
    func testAMarkdownPageRendersThemedWithCodeAndTasksAndGetsNoBridge() async throws {
        let doc = try writeMarkdown("doc.md", "# Title\n\n- [x] done\n- [ ] open\n\n```swift\nlet x = 1\n```\n")
        let page = try registry.webPage(for: try openLinkPage(doc), store: store)
        try await waitForScript("document.querySelector('h1')?.textContent ?? ''", in: page.webView) { $0 == "Title" }

        let rendered = try await page.webView.evaluateJavaScript("""
            [document.querySelectorAll('pre code .hljs-keyword').length > 0,
             document.querySelectorAll('li.task input[type=checkbox]:checked').length,
             document.querySelectorAll('li.task input[type=checkbox]:not(:checked)').length,
             document.getElementById('agterm-markdown') === null].join('|')
            """)
        XCTAssertEqual(rendered as? String, "true|1|1|true")
        let foreground = try await variable("--agterm-foreground", in: page.webView)
        XCTAssertFalse(foreground?.isEmpty ?? true)
        let helper = try await page.webView.evaluateJavaScript("typeof window.agterm + '|' + typeof window.webkit?.messageHandlers?.agterm")
        XCTAssertEqual(helper as? String, "undefined|undefined")
        let bridge = try await page.webView.evaluateJavaScript("typeof window.webkit?.messageHandlers?.agterm", in: nil,
                                                               contentWorld: HtmlOverlayBridge.world)
        XCTAssertEqual(bridge as? String, "undefined")
        XCTAssertEqual(current?.loadState, .loaded)
    }

    func testAMarkdownPageKeepsAuthoredMarkupInertAndLoadsOnlyEmbeddedPictures() async throws {
        _ = try writePNG("shot.png", width: 30)
        let source = """
            # Doc

            <script>document.title = 'ran'</script> <img src=x onerror="document.title = 'ran'">

            ![remote](https://example.com/r.png) ![inline](data:image/png;base64,iVBORw0KGgo=) ![local](shot.png)
            """
        let page = try registry.webPage(for: try openLinkPage(try writeMarkdown("doc.md", source)), store: store)
        page.webView.configuration.userContentController.addUserScript(WKUserScript(source: """
            document.addEventListener('securitypolicyviolation', e => {
              document.documentElement.dataset.blocked = (document.documentElement.dataset.blocked || '') + e.blockedURI + ' ';
            });
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: "probe")))
        try await waitForScript("document.querySelector('h1')?.textContent ?? ''", in: page.webView) { $0 == "Doc" }
        try await Task.sleep(for: .milliseconds(300))

        let blocked = try await page.webView.evaluateJavaScript("document.documentElement.dataset.blocked ?? ''")
        XCTAssertEqual(blocked as? String, "", "an authored picture source never reaches the document")
        let images = try await page.webView.evaluateJavaScript("""
            [document.images.length, document.images[0]?.getAttribute('src').startsWith('data:image/png;base64,iVBORw0KGgoAAAANSUhEUg'),
             [...document.querySelectorAll('.agterm-alt')].map(e => e.textContent).join(','),
             document.body.textContent.includes('<script>'), document.title].join('|')
            """)
        XCTAssertEqual(images as? String, "1|true|remote,inline|true|")
        try await waitForScript("document.images[0]?.naturalWidth ?? 0", in: page.webView) { $0 == "30" }
    }

    func testANativeMarkdownPageShowsMarkupAsTextAndReadsNoPictureOutsideItsFolder() async throws {
        _ = try writePNG("shot.png", width: 30)
        try FileManager.default.moveItem(atPath: try writePNG("out.png", width: 30), toPath: directory.appendingPathComponent("out.png").path)
        let overlay = try openMarkdown("doc.md", "# Doc\n\n<script>document.title = 'ran'</script>\n\n![in](shot.png) ![away](../out.png)\n")
        let page = try XCTUnwrap(registry.page(for: overlay, store: store) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView)
        try await waitFor("the page loads") { self.current?.loadState == .loaded }

        let text = try XCTUnwrap(view.body.textStorage)
        XCTAssertTrue(text.string.contains("<script>document.title = 'ran'</script>"))
        XCTAssertTrue(text.string.contains("[image: away]"))
        var pictures = 0
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value != nil { pictures += 1 }
        }
        XCTAssertEqual(pictures, 1)
    }

    func testALinkPageKeepsItsDocumentWhenItsOwnFileIsRetargetedOutsideTheFolder() async throws {
        let first = try writeMarkdown("a.md", "# A\n")
        try "# Outside\n".write(to: directory.appendingPathComponent("outside.md"), atomically: true, encoding: .utf8)
        let overlay = try openLinkPage(first)
        let page = try registry.webPage(for: overlay, store: store)
        try await waitForHeading("A", in: page.webView)
        try FileManager.default.removeItem(atPath: first)
        try FileManager.default.createSymbolicLink(atPath: first, withDestinationPath: directory.appendingPathComponent("outside.md").path)

        for target in [HtmlReloadTarget.current, .original] {
            XCTAssertNil(registry.reload(overlay.id, target: target, store: store))
            try await waitFor("reload settled") { self.current?.loadState == .loaded }
        }
        try await Task.sleep(for: .milliseconds(300))
        let heading = try await page.webView.evaluateJavaScript("document.querySelector('h1').textContent")
        XCTAssertEqual(heading as? String, "A")
        XCTAssertNil(current?.loadError)
    }

    func testAMarkdownReplicaRendersWithItsFetchedPictureAndNoBridge() async throws {
        let shot = try writePNG("shot.png", width: 40)
        let doc = pages.appendingPathComponent("doc.md")
        try "# Remote\n\n![s](shot.png) ![x](../outside.png)\n".write(to: doc, atomically: true, encoding: .utf8)

        let page = try registry.webPage(for: openReplica(doc.path, .markdown), store: store, replica: replicaLink())

        try await waitForScript("document.querySelector('h1')?.textContent ?? ''", in: page.webView) { $0 == "Remote" }
        try await waitForScript("document.querySelectorAll('img[src^=\"data:image/png\"]').length", in: page.webView) { $0 == "1" }
        XCTAssertEqual(fetched, [doc.path, shot])
        let bridge = try await page.webView.evaluateJavaScript("typeof window.webkit?.messageHandlers?.agterm", in: nil,
                                                               contentWorld: HtmlOverlayBridge.world)
        XCTAssertEqual(bridge as? String, "undefined")
    }

    private func writeMarkdown(_ name: String, _ text: String) throws -> String {
        let url = pages.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    private func openLinkPage(_ path: String) throws -> HtmlOverlay {
        let overlay = HtmlOverlay(source: .markdown(path: path), navigation: true,
                                  markdownLinks: try XCTUnwrap(MarkdownPage.linkGrant(for: path)))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }

    private func waitForHeading(_ text: String, in view: WKWebView) async throws {
        try await waitForScript("document.querySelector('h1')?.textContent ?? ''", in: view) { $0 == text }
    }

    private func openMarkdown(_ name: String, _ text: String) throws -> HtmlOverlay {
        let url = pages.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .markdown(path: url.path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }
}
