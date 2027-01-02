import XCTest
@testable import agterm
import agtermCore

@MainActor
final class NativeTextPageTests: HtmlPageTestCase {
    private static let patch = """
        diff --git a/a.swift b/a.swift
        --- a/a.swift
        +++ b/a.swift
        @@ -1,2 +1,2 @@
        -let a = 1
        +let a = 2
         let b = 3
        diff --git a/b.swift b/b.swift
        --- a/b.swift
        +++ b/b.swift
        @@ -1 +1 @@
        -let c = 1
        +let c = 2

        """

    private func shownNative(_ overlay: HtmlOverlay) async throws -> (NativeTextPage, NativeTextView, NSWindow) {
        let page = try XCTUnwrap(registry.page(for: overlay, store: store) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView)
        let window = try host(view)
        try await waitFor("the page loads") { self.current?.loadState == .loaded }
        XCTAssertTrue(window.makeFirstResponder(view.body))
        return (page, view, window)
    }

    // regression: esc closed the page behind an open file list, losing the reader's place
    func testEscapeClosesTheFileListThenTheSearchThenThePage() async throws {
        let (page, view, window) = try await shownNative(try openText("change.patch", Self.patch))
        try await waitFor("the file index builds") { self.current?.textFiles != nil }

        try sendKey("f", keyCode: 3, to: window)
        XCTAssertNotNil(view.listFrame)
        try await waitFor("the filter takes the keys") { view.listHoldsFocus }
        try sendEscape(to: window)
        try await waitFor("the list closes") { view.listFrame == nil }
        XCTAssertNotNil(current)

        store.setTextSearch(try XCTUnwrap(current).id, query: "let")
        page.apply(try XCTUnwrap(current))
        try await waitFor("the search reports") { self.current?.textSearch?.matches ?? 0 > 0 }
        try sendEscape(to: window)
        try await waitFor("the search clears") { self.current?.textSearch == nil }
        XCTAssertNotNil(current)

        try sendEscape(to: window)
        XCTAssertNil(current)
    }

    // regression: every wrap toggle moved the view up one line
    func testWrapKeepsTheLineAtTheTop() async throws {
        let text = (1...300).map { "line \($0) " + String(repeating: "word ", count: $0 % 3 == 0 ? 60 : 2) }.joined(separator: "\n")
        let (page, view, _) = try await shownNative(try openText("long.txt", text))
        view.scroll(toY: view.rowTop(120))
        let top = view.topLine

        for _ in 0..<3 {
            page.toggleWrap()
            XCTAssertEqual(view.topLine, top, "wrap \(view.wrapped)")
        }
    }

    func testPagingATableHidesNoRowUnderItsHeader() async throws {
        let text = (0...300).map { "\($0),name \($0),x" }.joined(separator: "\n")
        let (page, view, window) = try await shownNative(try openText("table.csv", text))
        // a row not laid out yet has only an estimated position
        view.settle(40)
        view.scroll(toY: view.rowTop(40) + 5)
        let area = view.visibleArea
        let last = try XCTUnwrap((40..<300).last { view.rowBottom($0) <= area.maxY })

        try sendKey(String(UnicodeScalar(NSPageDownFunctionKey)!), keyCode: 121, to: window)
        try await waitFor("the page moves") { view.visibleArea.minY > area.minY }
        XCTAssertLessThanOrEqual(view.visibleArea.minY + view.headerBand, view.rowTop(last + 1))

        let top = view.topLine
        page.toggleExpand()
        page.apply(try XCTUnwrap(current))
        try await waitFor("the file shows as written") { view.records == nil }
        XCTAssertEqual(view.topLine, top)
    }

    // regression: AppKit moved the scroll bars under the fade over wide text, which hid them
    func testScrollBarsStayAboveTheFadeAndTheTableHeader() async throws {
        let text = (0...300).map { "\($0),name \($0),\(String(repeating: "x", count: 400))" }.joined(separator: "\n")
        let (_, view, _) = try await shownNative(try openText("wide.csv", text))
        let scroll = try XCTUnwrap(view.body.enclosingScrollView)
        for style in [NSScroller.Style.legacy, .overlay] {
            scroll.scrollerStyle = style
            view.layoutSubtreeIfNeeded()
            let bars: [NSView] = [try XCTUnwrap(scroll.verticalScroller), try XCTUnwrap(scroll.horizontalScroller)]
            let lowest = try XCTUnwrap(scroll.subviews.firstIndex { bars.contains($0) })
            XCTAssertFalse(scroll.subviews[lowest...].contains { $0 is NativeTextEdge || $0 is NativeTextHeader }, "\(style.rawValue)")
        }
    }

    // regression: a far find step or line target scrolled to an estimated position and drawing left it off screen
    func testFarTargetsLandOnScreen() async throws {
        let text = (1...300).map { "2026-12-20 10:00:00 INFO worker[\($0 % 4)] processed batch \($0)" }.joined(separator: "\n")
        let view = try await shownLarge(try openText("app.log", text))
        let page = try XCTUnwrap(registry.existing(try XCTUnwrap(current).id) as? NativeTextPage)
        for end in 1..."batch 29".count { page.typed(String("batch 29".prefix(end))) }
        page.jump(forward: true)
        XCTAssertEqual(current?.textSearch?.current, 2)
        try assertShows(289, in: view)

        XCTAssertTrue(store.closeOverlay(session.id))
        try assertShows(289, in: try await shownLarge(try openText("app.log", text, line: 290)))
    }

    private func shownLarge(_ overlay: HtmlOverlay) async throws -> NativeTextView {
        let view = try XCTUnwrap(registry.page(for: overlay, store: store).view as? NativeTextView)
        _ = try host(view, in: NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 480), styleMask: [.titled],
                                         backing: .buffered, defer: false))
        try await waitFor("the page loads") { self.current?.loadState == .loaded }
        return view
    }

    private func assertShows(_ line: Int, in view: NativeTextView, file: StaticString = #filePath, lineNumber: UInt = #line) throws {
        let layout = try XCTUnwrap(view.body.layoutManager), container = try XCTUnwrap(view.body.textContainer)
        layout.ensureLayout(for: container)
        let area = view.visibleArea
        XCTAssertTrue(area.minY <= view.rowTop(line) && view.rowBottom(line) <= area.maxY,
                      "area \(area) row \(view.rowTop(line)) top \(view.topLine)", file: file, line: lineNumber)
    }

    private func run(_ action: TextPageAction) async -> ControlResponse {
        await TextPageActions(slot: store.htmlOverlay(session.id, pane: nil), remote: false, markdown: true, sessionID: session.id,
                              sink: store) { self.registry.existing($0)?.textSteps }.run(action)
    }

    // a control reply read back before the model took the page's answer showed the previous position
    func testControlStepsAnswerWhatTheModelAlreadyHolds() async throws {
        let overlay = try openText("change.patch", Self.patch)
        let page = try XCTUnwrap(registry.page(for: overlay, store: store) as? NativeTextPage)
        let early = await run(.changes(forward: true))
        XCTAssertFalse(early.ok, "a step before the page loads is refused")

        _ = try await shownNative(overlay)
        _ = await run(.search(.query("let")))
        page.apply(try XCTUnwrap(current))
        let next = await run(.search(.next))
        XCTAssertEqual(next.result?.text, "2 of 5")
        XCTAssertEqual(current?.textSearch, TextSearch(query: "let", matches: 5, current: 2))
        let change = await run(.changes(forward: true))
        XCTAssertEqual(change.result?.text, "1 of 2")
        XCTAssertEqual(current?.textChanges, TextChanges(count: 2, current: 1))
        let file = await run(.files("2"))
        XCTAssertEqual(file.result?.text, "2 of 2: b.swift")
        XCTAssertEqual(current?.textFiles?.current, 2)
        for signed in ["-9223372036854775808", "+1"] {
            let refused = await run(.files(signed))
            XCTAssertFalse(refused.ok, signed)
        }
    }

    // regression: a query typed while a reload was read kept the outgoing document's matches
    func testAQueryTypedDuringAReloadSearchesTheTextThatArrives() async throws {
        let overlay = try openText("shrink.txt", Array(repeating: "let x", count: 40).joined(separator: "\n"))
        let (page, _, _) = try await shownNative(overlay)
        try "let y\n".write(to: pages.appendingPathComponent("shrink.txt"), atomically: true, encoding: .utf8)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        page.apply(try XCTUnwrap(current))
        page.typed("let")
        try await waitFor("the new text is searched") { self.current?.textSearch?.matches == 1 }
    }

    // regression: zoom during reload kept matches from the old text
    func testAZoomDuringAHeldReloadLeavesTheSearchToTheTextThatArrives() async throws {
        let reads = HeldReads(first: Array(repeating: "let x", count: 40).joined(separator: "\n"))
        let link = HtmlReplicaLink(fetch: { _, _ in reads.next() }, bridge: { _ in throw PageServeClient.Failure.closed },
                                   logTail: { _ in throw PageServeClient.Failure.refused("not a log page") })
        let overlay = openReplica("/origin/shrink.txt", .text(line: nil))
        let page = try XCTUnwrap(registry.page(for: overlay, store: store, replica: link) as? NativeTextPage)
        let view = try XCTUnwrap(page.view as? NativeTextView)
        _ = try host(view)
        try await waitFor("the page loads") { self.current?.loadState == .loaded }
        page.typed("let")
        try await waitFor("the search reports") { self.current?.textSearch?.matches == 40 }

        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        page.apply(try XCTUnwrap(current))
        try await waitFor("the reload is held") { reads.held != nil }
        let row = view.rowTop(1)
        page.setZoom(2)
        try await waitFor("the zoom repaints") { view.rowTop(1) > row }
        reads.release("let y\n")
        try await waitFor("the new text is searched") { self.current?.textSearch?.matches == 1 }
    }

    private func shownLog(_ name: String, _ text: String, tail: Int) async throws -> (NativeTextPage, NativeTextView, URL) {
        let url = pages.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        let overlay = HtmlOverlay(source: .text(path: url.path, line: nil), textLog: TextLog(tail: tail, follow: true))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let (page, view, _) = try await shownNative(overlay)
        return (page, view, url)
    }

    private func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    func testAFollowedLogEditsItsTextInPlace() async throws {
        let long = String(repeating: "word ", count: 60)
        let first = (1...40).map { "\($0) \(long)\n" }.joined() + "\u{1B}[31mred\nhalf nee"
        let (page, view, url) = try await shownLog("app.log", first, tail: 42)
        let follower = try XCTUnwrap(page.follower)
        page.toggleWrap()
        page.typed("needle")
        let storage = try XCTUnwrap(view.body.textStorage)
        view.body.setSelectedRange((storage.string as NSString).range(of: "half"))

        for step in ["dle\n", "41 \(long)\n", "plain \u{1B}[0mend\n"] + (42...80).map({ "\($0) \(long)\n" }) {
            try append(step, to: url)
            await follower.tick()
            let shown = try XCTUnwrap(follower.snapshot)
            XCTAssertEqual(storage.string, StyledText.parse(shown.text).plain)
            XCTAssertEqual(page.shown?.document.lines, TextLineIndex(storage.string as NSString))
            XCTAssertTrue(view.atEnd)
            XCTAssertEqual((storage.string as NSString).substring(with: view.body.selectedRange()), "half")
            guard step.hasPrefix("dle") else { continue }
            XCTAssertEqual(current?.textSearch?.current, 1)
        }

        let kept = (storage.string as NSString).range(of: "plain ")
        guard kept.location != NSNotFound else { return XCTFail("the kept line is gone") }
        XCTAssertNotEqual(storage.attribute(.foregroundColor, at: kept.location, effectiveRange: nil) as? NSColor, page.theme.textColor)
    }

    func testAPauseKeepsWhatIsOnScreenUntilTheResume() async throws {
        let (page, view, url) = try await shownLog("tail.json", "[1]\n", tail: 50)
        page.typed("1")
        try append("[1]\n", to: url)
        await page.follower?.tick()
        XCTAssertTrue(page.rebuilding)
        page.setFollowing(false)
        XCTAssertEqual(current?.logState?.report.lines, 1)
        XCTAssertEqual(page.follower?.text, page.shown?.document.log)

        page.setFollowing(true)
        try await waitFor("the resume catches up") { view.body.string == "[1]\n[1]\n" }
        XCTAssertEqual(current?.logState?.report.lines, 2)
        XCTAssertEqual(current?.textSearch, TextSearch(query: "1", matches: 2, current: 1))
    }

    // regression: line breaks inside an escape made a front cut run past the shown text and crash
    func testALogWhoseEscapeHidesLinesIsRebuilt() throws {
        func text(_ text: String) -> LogFollower.Text {
            .init(snapshot: LogTail.Snapshot(text: text, lines: 1, clipped: false),
                  stamp: BoundedFile.FileStamp(device: 1, inode: 1, size: text.utf8.count, modifiedSeconds: 0, modifiedNanoseconds: 0))
        }
        for shown in ["\u{1B}]0;a\nb\nc\nd\u{7}1\n2\n3\n4\n5\n", "1\n2\n3\n4\n5\n\u{1B}]0;a\nb\nc\nd\n"] {
            let document = NativeTextDocument(log: text(shown), path: "app.log")
            XCTAssertNil(document.cut(dropping: 3))
            XCTAssertNil(document.appending("x\n", dropped: 3, log: text("x\n"), path: "app.log"))
        }
    }

    func testInsertTypesIntoTheFieldThatHoldsTheKeys() async throws {
        let (page, view, window) = try await shownNative(try openText("change.patch", Self.patch))
        try await waitFor("the file index builds") { self.current?.textFiles != nil }
        page.focusSearch()
        try await waitFor("find takes the keys") { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let find = try XCTUnwrap(window.firstResponder as? NSTextView)
        XCTAssertTrue(page.holdsField(find))
        XCTAssertTrue(page.holdsFocus)
        XCTAssertTrue(ControlServer.insert("let", into: find, of: page).ok)
        XCTAssertEqual(current?.textSearch?.query, "let")

        page.toggleList(.parts)
        try await waitFor("the filter takes the keys") { view.listHoldsFocus }
        let filter = try XCTUnwrap(window.firstResponder as? NSTextView)
        let reply = ControlServer.insert("b.", into: filter, of: page)
        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(ControlServer.pressReturn(in: window).ok)
        XCTAssertEqual(current?.textFiles?.current, 2, "Return in the filter goes to the file it left")
        XCTAssertEqual(current?.textSearch?.query, "let")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let other = try host(field)
        XCTAssertTrue(other.makeFirstResponder(field))
        XCTAssertFalse(page.holdsField(try XCTUnwrap(field.currentEditor() as? NSTextView)))
    }
}

@MainActor
private final class HeldReads {
    private let first: String
    private var served = 0
    private(set) var held: AsyncThrowingStream<Data, Error>.Continuation?

    init(first: String) {
        self.first = first
    }

    func next() -> HtmlPageResource {
        served += 1
        guard served > 1 else {
            let data = Data(first.utf8)
            return HtmlPageResource(mimeType: "text/plain", chunks: AsyncThrowingStream { $0.yield(data); $0.finish() })
        }
        return HtmlPageResource(mimeType: "text/plain", chunks: AsyncThrowingStream { self.held = $0 })
    }

    func release(_ text: String) {
        held?.yield(Data(text.utf8))
        held?.finish()
    }
}
