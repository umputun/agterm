import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class MarkdownPageRenderingTests: HtmlPageTestCase {
    func testAMarkdownPageRendersThemedWithCodeAndTasksAndGetsNoBridge() async throws {
        let doc = try writeMarkdown("doc.md", "# Title\n\n- [x] done\n- [ ] open\n\n```swift\nlet x = 1\n```\n")
        let page = phoneWebPage(try openLinkPage(doc))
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
        let page = phoneWebPage(try openLinkPage(try writeMarkdown("doc.md", source)))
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

    func testALinkPageReadsNothingOutsideItsFolderThroughALinkAReloadOrHistory() async throws {
        let first = try writeMarkdown("a.md", "# A\n\n[next](b.md)\n")
        let second = try writeMarkdown("b.md", "# B\n")
        let outside = directory.appendingPathComponent("outside.md").path
        try "# Outside\n".write(toFile: outside, atomically: true, encoding: .utf8)
        let overlay = try openLinkPage(first)
        let page = try XCTUnwrap(registry.page(for: overlay, store: store) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView)
        try await waitFor("a shows") { view.body.string.hasPrefix("A") && self.current?.loadState == .loaded }
        try "# A2\n\n[next](b.md)\n".write(toFile: first, atomically: true, encoding: .utf8)
        XCTAssertNil(registry.reload(overlay.id, target: .original, store: store))
        try await waitFor("the changed a shows") { view.body.string.hasPrefix("A2") && self.current?.loadState == .loaded }
        XCTAssertEqual(current?.current?.canGoBack, false)
        page.follow(.document(path: "b.md", fragment: nil))
        try await waitFor("b shows") { view.body.string.hasPrefix("B") && self.current?.loadState == .loaded }
        try FileManager.default.removeItem(atPath: first)
        try FileManager.default.createSymbolicLink(atPath: first, withDestinationPath: outside)

        XCTAssertNil(registry.reload(overlay.id, target: .original, store: store))
        try await waitFor("the original reload settles") { self.current?.loadState == .loaded }
        XCTAssertNil(registry.navigate(overlay.id, .back))
        try await waitFor("back settles") { self.current?.loadState == .loaded }
        page.follow(.document(path: "../outside.md", fragment: nil))
        try await waitFor("the escaping link settles") { self.current?.loadState == .loaded }

        XCTAssertTrue(view.body.string.hasPrefix("B"))
        XCTAssertEqual(current?.current?.page, second)
        XCTAssertEqual(current?.current?.canGoBack, true)
        XCTAssertNil(current?.loadError)
    }

    // regression: a heading step stopped above the heading, and a link to a shorter page measured the old headings
    func testHeadingStepsPutTheHeadingOnTopAndALinkedPageStartsItsOwnHeadings() async throws {
        let body = (1...6).map { "## Part \($0)\n\n```\n" + String(repeating: "code\n", count: 12) + "```\n" }
        let first = try writeMarkdown("a.md", "# A\n\n[next](b.md)\n\n" + body.joined(separator: "\n"))
        _ = try writeMarkdown("b.md", "# B\n\ntext\n")
        let overlay = try openLinkPage(first)
        let page = try XCTUnwrap(registry.page(for: overlay, store: store) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView)
        let window = try host(view)
        try await waitFor("a shows its headings") { self.current?.textFiles?.count == 7 }
        XCTAssertTrue(window.makeFirstResponder(view.body))

        for key in ["]", "]", "]", "["] {
            try sendKey(key, keyCode: key == "]" ? 30 : 33, to: window)
        }
        XCTAssertEqual(current?.textFiles?.path, "Part 2")
        let heading = (view.body.string as NSString).range(of: "Part 2")
        XCTAssertEqual(view.rect(of: heading).minY - view.body.textContainerOrigin.y, view.visibleArea.minY, accuracy: 1)

        page.follow(.document(path: "b.md", fragment: nil))
        try await waitFor("b shows") { view.body.string.hasPrefix("B") && self.current?.loadState == .loaded }
        try await waitFor("b reports its one heading") { self.current?.textFiles?.count == 1 }
        try sendKey("]", keyCode: 30, to: window)
        XCTAssertEqual(current?.textFiles?.path, "B")
    }

    func testAWebLinkOpensNothingUntilTheUserApprovesIt() async throws {
        let overlay = try openMarkdown("doc.md", "# Doc\n\n[site](https://example.com/x)\n")
        let page = try XCTUnwrap(registry.page(for: overlay, store: store) as? NativeTextPage)
        try await waitFor("the page loads") { self.current?.loadState == .loaded }
        let url = try XCTUnwrap(URL(string: "https://example.com/x"))

        page.follow(.web(url))
        page.follow(.web(url))
        page.setOnScreen(false)
        browser.answers[0](true)
        XCTAssertEqual(browser.prompts, [url])
        XCTAssertEqual(browser.dismissals, 1)
        XCTAssertEqual(browser.opened, [])

        page.setOnScreen(true)
        page.follow(.web(url))
        browser.answers[1](true)
        XCTAssertEqual(browser.opened, [url])
    }

    func testAMarkdownReplicaRendersWithItsFetchedPictureAndNoBridge() async throws {
        let shot = try writePNG("shot.png", width: 40)
        let doc = pages.appendingPathComponent("doc.md")
        try "# Remote\n\n![s](shot.png) ![x](../outside.png)\n".write(to: doc, atomically: true, encoding: .utf8)

        let page = phoneWebPage(openReplica(doc.path, .markdown), replica: replicaLink())

        try await waitForScript("document.querySelector('h1')?.textContent ?? ''", in: page.webView) { $0 == "Remote" }
        try await waitForScript("document.querySelectorAll('img[src^=\"data:image/png\"]').length", in: page.webView) { $0 == "1" }
        XCTAssertEqual(fetched, [doc.path, shot])
        let bridge = try await page.webView.evaluateJavaScript("typeof window.webkit?.messageHandlers?.agterm", in: nil,
                                                               contentWorld: HtmlOverlayBridge.world)
        XCTAssertEqual(bridge as? String, "undefined")
    }

    func testANativeMarkdownReplicaFetchesItsPictureAndLinkedFileFromTheOtherMac() async throws {
        let shot = try writePNG("shot.png", width: 40)
        let doc = try writeMarkdown("doc.md", "# Remote\n\n![s](shot.png)\n")
        let next = try writeMarkdown("next.md", "# Next\n")
        let overlay = HtmlOverlay(source: .replica(path: doc, content: .markdown), navigation: true, replicaOf: UUID(),
                                  markdownLinks: MarkdownLinkGrant(path: doc, root: pages.path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try XCTUnwrap(registry.page(for: overlay, store: store, replica: replicaLink()) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView)
        try await waitFor("the page loads") { view.body.string.hasPrefix("Remote") && self.current?.loadState == .loaded }
        let picture = (view.body.string as NSString).range(of: "\u{FFFC}")
        XCTAssertNotEqual(picture.location, NSNotFound)
        if picture.location != NSNotFound {
            XCTAssertNotNil(view.body.textStorage?.attribute(.attachment, at: picture.location, effectiveRange: nil))
        }

        page.follow(.document(path: "next.md", fragment: nil))
        try await waitFor("the linked file shows") { view.body.string.hasPrefix("Next") }
        XCTAssertEqual(fetched, [doc, shot, next])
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

    private func openMarkdown(_ name: String, _ text: String) throws -> HtmlOverlay {
        let url = pages.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .markdown(path: url.path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }
}
