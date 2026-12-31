import WebKit
import XCTest
@testable import agterm
import agtermCore

private final class KeyHoverWindow: NSWindow {
    override var isKeyWindow: Bool { true }

    func hover(_ view: NSView, at point: NSPoint) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        for area in view.trackingAreas where area.options.contains(.mouseMoved) {
            (area.owner as? NSObject)?.perform(#selector(NSResponder.mouseMoved(with:)), with: event)
        }
    }
}

@MainActor
final class HtmlOverlayWebViewTests: HtmlPageTestCase {
    private static let code = "document.querySelector('pre code')?.textContent ?? ''"
    private static let count = "document.querySelector('.agterm-count')?.textContent ?? ''"

    private func failedViewer(markdown: Bool = false) async throws -> (HtmlOverlay, any OverlayPage, CancelRecordingWindow) {
        let gone = pages.appendingPathComponent(markdown ? "gone.md" : "gone.png").path
        let overlay = HtmlOverlay(source: markdown ? .markdown(path: gone) : .image(path: gone))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store)
        let window = CancelRecordingWindow()
        _ = try host(page.view, in: window)
        window.makeKeyAndOrderFront(nil)
        try await waitFor("the missing file failed") { self.current?.loadState == .failed }
        window.makeFirstResponder(page.focusView)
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

    func testWebKitReturnsOnlyTheCtrlTabThePageLeavesUnused() async throws {
        let url = pages.appendingPathComponent("keys.html")
        try """
            <script>let seen = 0; addEventListener('keydown', e => { if (e.key !== 'Tab') return; seen++; if (seen === 1) e.preventDefault() })</script>
            """.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true, pageKeysFirst: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let view = try XCTUnwrap(registry.page(for: overlay, store: store) as? HtmlOverlayPage).webView
        let window = try host(view)
        defer { window.orderOut(nil) }
        var returned: [Bool] = []
        registry.returnCtrlTab = { returned.append($1) }
        defer { registry.returnCtrlTab = nil }
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(view))
        try await waitFor("the page loaded") { self.current?.loadState == .loaded }
        XCTAssertEqual(view.takesKeysFirst?(), true)
        for (key, mods) in [("\t", NSEvent.ModifierFlags.control), ("\t", .control), ("\u{19}", [.control, .shift])] {
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: 48)))
        }
        try await waitForScript("seen", in: view) { $0 == "3" }
        try await waitFor("the unused presses came back") { returned == [false, true] }
    }

    private func keysFirstPage(_ html: String) async throws -> (HtmlOverlayWebView, NSWindow) {
        let url = pages.appendingPathComponent("shortcut.html")
        try html.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true, pageKeysFirst: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let view = try registry.webPage(for: overlay, store: store).webView
        let window = try host(view)
        try await waitFor("the page loaded") { self.current?.loadState == .loaded }
        return (view, window)
    }

    private func kept(_ event: NSEvent, by view: HtmlOverlayWebView) async throws -> Bool? {
        let ask = try XCTUnwrap(view.askKey)
        var answer: Bool?
        ask(event) { answer = $0 }
        try await waitFor("the page answered") { answer != nil }
        return answer
    }

    private func run(_ script: String, in view: HtmlOverlayWebView) async throws -> String? {
        try await view.callAsyncJavaScript(script, contentWorld: .page) as? String
    }

    func testAPageIsAskedForAShortcutWhereItsKeyboardIsAndKeepsItOnlyByCancelling() async throws {
        let (view, window) = try await keysFirstPage("""
            <img name='activeElement'><img name='defaultView'><textarea id='t'>one two</textarea><iframe id='near'></iframe><iframe id='far' sandbox srcdoc='<p>far</p>'></iframe>
            <script>
            let seen = [], keep = false
            const log = name => e => { seen.push([name, e.key, e.code, e.keyCode, e.metaKey, e.shiftKey, e.repeat].join()); if (keep) e.preventDefault() }
            addEventListener('keydown', log('page'))
            document.getElementById('t').addEventListener('keydown', e => { if (!keep) e.stopPropagation(); log('field')(e) })
            </script>
            """)
        defer { window.orderOut(nil) }
        let event = try keyEvent("\u{f700}", keyCode: 126, modifiers: [.command, .shift, .function, .numericPad], in: window)
        func kept() async throws -> Bool? { try await self.kept(event, by: view) }
        func run(_ script: String) async throws -> String? { try await self.run(script, in: view) }

        _ = try await run("t.focus(); t.setSelectionRange(3, 3)")
        let unused = try await kept()
        XCTAssertEqual(unused, false)
        let first = try await run("return [seen.join('|'), t.selectionStart, t.selectionEnd].join(' ')")
        XCTAssertEqual(first, "field,ArrowUp,ArrowUp,38,true,true,false 3 3")
        _ = try await run("keep = true")
        let cancelled = try await kept()
        XCTAssertEqual(cancelled, true)

        _ = try await run("""
            seen = []
            const child = near.contentDocument, input = child.body.appendChild(child.createElement('input'))
            child.addEventListener('keydown', log('child'))
            input.focus()
            """)
        let childKept = try await kept()
        XCTAssertEqual(childKept, true)
        _ = try await run("far.focus()")
        let farKept = try await kept()
        XCTAssertEqual(farKept, false)
        let last = try await run("return seen.join('|')")
        XCTAssertEqual(last, "child,ArrowUp,ArrowUp,38,true,true,false")
    }

    // a page that sends on ⌘Return would send text the input method has not finished
    func testAShortcutSaysWhetherItsFieldHasAnOpenComposition() async throws {
        let (view, window) = try await keysFirstPage("""
            <textarea id='t'></textarea><iframe id='near' srcdoc="<input id='i'>"></iframe>
            <script>
            let composing = false, seen = ''
            const watch = doc => {
              doc.addEventListener('compositionstart', () => { composing = true })
              doc.addEventListener('compositionend', () => { composing = false })
              doc.addEventListener('keydown', e => { seen = String(e.isComposing) })
            }
            watch(document)
            </script>
            """)
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(view))
        try await waitForScript("near.contentDocument?.getElementById('i') != null", in: view) { $0 == "true" }
        _ = try await run("watch(near.contentDocument)", in: view)
        let input = try XCTUnwrap(view as Any as? NSTextInputClient)
        let anywhere = NSRange(location: NSNotFound, length: 0)
        let event = try keyEvent("\r", keyCode: 36, modifiers: .command, in: window)
        for field in ["t", "near.contentDocument.getElementById('i')"] {
            _ = try await run("\(field).focus()", in: view)
            input.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: anywhere)
            try await waitForScript("composing", in: view) { $0 == "true" }
            _ = try await kept(event, by: view)
            let during = try await run("return seen", in: view)
            XCTAssertEqual(during, "true", field)
            input.insertText("か", replacementRange: anywhere)
            try await waitForScript("composing", in: view) { $0 == "false" }
            _ = try await kept(event, by: view)
            let after = try await run("return seen", in: view)
            XCTAssertEqual(after, "false", field)
        }
    }

    // regression: `&` on a French layout reached the page as ArrowUp's code
    func testAShortcutsKeyCodeNeverNamesAnotherKey() {
        for (key, typed, expected) in [(UInt16(18), "&", 55), (30, "+", 187), (19, "é", 50), (27, "ß", 189), (0, "q", 81), (87, "5", 101)] {
            XCTAssertEqual(PageKey.legacyCode(key, typing: typed), expected, typed)
        }
    }

    // a page's tooltip stayed on screen over what hid or covered the page
    func testAPageOutOfSightKeepsNoToolTip() async throws {
        let url = pages.appendingPathComponent("tip.html")
        try """
            <style>body{margin:0}div{height:50vh}</style><div title='one'></div>
            <div title='two' onmouseover='seen = true'></div><script>seen = false</script>
            """.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let view = try registry.webPage(for: overlay, store: store).webView
        let window = KeyHoverWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        _ = try host(view, in: window)
        defer { window.orderOut(nil) }
        window.orderFrontRegardless()
        try await waitForScript("window.seen", in: view) { $0 == "false" }
        let hasToolTip = { view.trackingAreas.contains { ($0.owner as? NSObject)?.className == "NSToolTipManager" } }

        view.toolTipsShown = true
        try window.hover(view, at: NSPoint(x: 200, y: 75))
        try await waitFor("the page set its tooltip") { hasToolTip() }
        view.toolTipsShown = false
        XCTAssertFalse(hasToolTip())

        try window.hover(view, at: NSPoint(x: 200, y: 225))
        try await waitForScript("window.seen", in: view) { $0 == "true" }
        XCTAssertFalse(hasToolTip())

        view.toolTipsShown = true
        XCTAssertTrue(hasToolTip())

        // an area left behind points at a freed tooltip, and the next pointer move crashes the app
        view.toolTipsShown = false
        XCTAssertFalse(hasToolTip())
    }

    func testAFailedViewerLeavesMenuChordsToTheMenuAndClosesOnlyOnABareEscape() async throws {
        for markdown in [false, true] {
            let (overlay, page, window) = try await failedViewer(markdown: markdown)
            defer { window.orderOut(nil) }
            XCTAssertTrue(page.holdsFocus)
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

    func testEscapeLeavesAPageUnderAnOpenPalette() async throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        let palette = PaletteController()
        fixture.actions.palette = palette
        GhosttySurfaceView.actions = fixture.actions
        defer { GhosttySurfaceView.actions = nil }
        let (overlay, _, window) = try await failedViewer()
        defer { window.orderOut(nil) }
        WindowRegistry.shared.register(try XCTUnwrap(fixture.library.activeWindowID), window: window)

        palette.open(.actions)
        try sendEscape(to: window)
        XCTAssertNotNil(store.htmlOverlaySlot(overlay.id))

        palette.close()
        try sendEscape(to: window)
        XCTAssertNil(store.htmlOverlaySlot(overlay.id))
    }

    func testAnInsertReplacesTheSelectionAndRefusesWhatTheFieldWouldCutOrCancel() async throws {
        let url = pages.appendingPathComponent("form.html")
        try """
            <textarea id='t'>hello world</textarea><input id='i' maxlength='5' value='ab'><textarea id='c'>x</textarea><p id='agtermInsert'></p>
            <script>document.getElementById('c').addEventListener('beforeinput', e => e.preventDefault())</script>
            """.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let (page, window) = try shown(overlay)
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(page.webView))
        try await waitForScript("document.getElementById('c') !== null", in: page.webView) { $0 == "true" }

        try await select("t", from: 6, to: 11, in: page.webView)
        let textarea = await page.preflightInsert("dictated\nline", token: "t")
        XCTAssertEqual(textarea, .ready)
        page.webView.insertText("dictated\nline")
        let confirmed = await page.verifyInsert(token: "t")
        XCTAssertTrue(confirmed)
        try await waitForScript("document.getElementById('t').value", in: page.webView) { $0 == "hello dictated\nline" }

        try await select("i", from: 2, to: 2, in: page.webView)
        let limited = await page.preflightInsert("cdefgh", token: "i")
        XCTAssertEqual(limited, .tooLong)
        try await waitForScript("document.getElementById('i').value", in: page.webView) { $0 == "ab" }

        try await select("c", from: 0, to: 1, in: page.webView)
        let cancelling = await page.preflightInsert("x", token: "c")
        XCTAssertEqual(cancelling, .ready)
        page.webView.insertText("x")
        let cancelled = await page.verifyInsert(token: "c")
        XCTAssertFalse(cancelled)
        try await waitForScript("document.getElementById('c').value", in: page.webView) { $0 == "x" }
    }

    private func select(_ id: String, from start: Int, to end: Int, in view: WKWebView) async throws {
        _ = try await view.evaluateJavaScript("document.getElementById('\(id)').focus(); "
                                              + "document.getElementById('\(id)').setSelectionRange(\(start), \(end)); 0")
    }
}

private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
