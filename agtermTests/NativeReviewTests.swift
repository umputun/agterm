import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class NativeReviewTests: HtmlPageTestCase {
    private func openReview(_ name: String, _ text: String, cards: [ReviewCard] = [], pane: OverlayPane? = nil, fit: Bool = false) async throws -> (NativeTextPage, NativeReview, NSWindow) {
        let review = Review(title: name, path: name, kind: .document, cards: cards)
        let source = ReviewSource(review: review, text: text, content: ReviewSource.content(text, of: review), fit: fit)
        _ = try store.openReview(source, in: session.id, pane: pane).get()
        func shown() -> HtmlOverlay? { pane.map { session.paneOverlay($0)?.html } ?? current }
        let page = try XCTUnwrap(registry.page(for: try XCTUnwrap(shown()), store: store) as? NativeTextPage)
        let window = try host(page.view)
        try await waitFor("the page loads") { shown()?.loadState == .loaded }
        return (page, try XCTUnwrap(page.review), window)
    }

    private func draft(_ review: NativeReview) -> ReviewDraft? { ReviewRegistry.shared.entry(review.review.id)?.draft }

    func testTypingInANoteStaysInTheNote() async throws {
        let (page, review, window) = try await openReview("notes.txt", "one\ntwo\nthree\n")
        XCTAssertTrue(window.makeFirstResponder(page.textView.body))
        review.clicked(1)
        try await waitFor("the editor takes the keyboard") { review.editorBox?.owns(window.firstResponder) == true }
        XCTAssertEqual(KeyboardMonitor.focus(of: window.firstResponder), .textEditor)
        XCTAssertTrue(page.focusView === window.firstResponder, "focus coming back to the page goes to the open note")

        for (key, code) in [("j", UInt16(38)), ("w", 13)] { try sendKey(key, keyCode: code, to: window) }
        XCTAssertEqual(review.model.editor?.text, "jw")
        XCTAssertTrue(ControlServer.pressReturn(in: window, modifiers: .command).ok)
        XCTAssertEqual(draft(review)?.notes, [ReviewNote(anchor: ReviewAnchor(lines: ReviewLines(2, 2)), text: "jw")])
        XCTAssertTrue(window.firstResponder === page.textView.body)
    }

    // regression: a review that crashed agterm was restored and drawn at every start, and crashed each one
    func testAReviewAgtermDiedOpeningIsDrawnOnlyWhenAskedFor() async throws {
        let marks = directory.appendingPathComponent("opening"), review = Review(title: "notes.md", path: "notes.md", kind: .document)
        let mark = marks.appendingPathComponent(review.id.uuidString)
        try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
        try Data().write(to: mark)
        let held = HeldReviews(), check = registry.openingCheck
        held.load(from: marks)
        (registry.heldReviews, registry.openingCheck) = (held, .milliseconds(20))
        defer { (registry.heldReviews, registry.openingCheck) = (.shared, check) }

        _ = try store.openReview(ReviewSource(review: review, text: "one\n", content: ReviewSource.content("one\n", of: review)), in: session.id, pane: nil).get()
        _ = try ReviewRegistry.shared.apply(.note(ReviewAnchor(), "keep me"), to: review.id).get()
        let overlay = try XCTUnwrap(current), page = registry.page(for: overlay, store: store)
        XCTAssertTrue(page is HeldReviewPage)
        try await waitFor("the reason shows") { self.current?.loadError == HeldReviewPage.reason }
        let window = try host(page.view)
        XCTAssertTrue(window.makeFirstResponder(page.focusView))
        try sendKey("\u{1B}", keyCode: 53, to: window)
        page.reviewed?.stepBack()
        try await waitFor("the notes are asked about") { page.reviewed?.status.alert?.confirms == true }
        try sendKey("\u{1B}", keyCode: 53, to: window, repeating: true)
        XCTAssertEqual(ReviewRegistry.shared.entry(review.id)?.draft.notes.map(\.text), ["keep me"])

        XCTAssertNil(registry.reload(overlay.id, target: .current, store: store))
        try await waitFor("the review opens") { self.current?.loadState == .loaded && self.registry.existing(overlay.id) is NativeTextPage }
        try await waitFor("its mark is gone") { !FileManager.default.fileExists(atPath: mark.path) }
        XCTAssertEqual(ReviewRegistry.shared.entry(review.id)?.draft.notes.map(\.text), ["keep me"])
    }

    // regression: the Files page took ⌘↵ ahead of the editor and saved the note without the character being composed
    func testSubmitInAFolderReviewWaitsForAComposition() async throws {
        let root = directory.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: root.appendingPathComponent("a.txt"))
        let source = try ReviewSource.read(ReviewOpenRequest(kind: .folder, file: root.path, path: root.path), in: directory)
        _ = try store.openReview(source, in: session.id, pane: nil).get()
        let page = try XCTUnwrap(registry.page(for: try XCTUnwrap(current), store: store) as? FilesPage)
        let window = try host(page.view)
        try await waitFor("the file shows") { page.review?.versions.shown?.path == "a.txt" }
        let review = try XCTUnwrap(page.reviewText?.review)
        XCTAssertTrue(window.makeFirstResponder(page.reviewText?.textView.body))
        review.write(.note(ReviewAnchor(path: "a.txt")))
        try await waitFor("the editor takes the keyboard") { review.editorBox?.owns(window.firstResponder) == true }

        let editor = try XCTUnwrap(window.firstResponder as? NSTextView), end = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: end)
        try sendKey("\r", keyCode: 36, modifiers: .command, to: window)
        XCTAssertNotNil(review.model.editor)
        editor.insertText("é", replacementRange: end)
        try sendKey("\r", keyCode: 36, modifiers: .command, to: window)
        XCTAssertEqual(draft(review)?.notes.map(\.text), ["é"])
    }

    // a view still drawing the old overlay built its page again, which took the review from the page that showed it
    func testAReviewMovedToAnotherSessionStaysOnThePageThere() async throws {
        registry.heldReviews = HeldReviews()
        let (_, first, window) = try await openReview("notes.md", "one\ntwo\n")
        let left = try XCTUnwrap(current)
        let target = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        let refusal = await store.moveReview(first.review.id, to: target.id)
        XCTAssertNil(refusal)
        let page = try XCTUnwrap(registry.viewPage(for: try XCTUnwrap(target.htmlOverlay), store: store, backgroundColor: nil) as? NativeTextPage)
        window.contentView = page.view
        let marks = directory.appendingPathComponent("opening"), mark = marks.appendingPathComponent(first.review.id.uuidString)
        registry.heldReviews.load(from: marks)
        registry.heldReviews.begin(first.review.id, on: page.id)
        defer { registry.heldReviews = .shared }
        try await waitFor("the page loads there") { page.bar.review?.ready == true }

        let stale = registry.viewPage(for: left, store: store, backgroundColor: nil)
        for _ in 0..<50 { await Task.yield() }
        withExtendedLifetime(stale) {}
        XCTAssertNil(registry.existing(left.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: mark.path), "the page there is still protected")
        page.review?.write(.note(ReviewAnchor()))
        page.review?.typed("still here")
        XCTAssertEqual(page.review?.save(), true)
        XCTAssertEqual(draft(first)?.notes.map(\.text), ["still here"])
    }

    // a viewer drops its page once this Mac agrees, and what the disk refused was gone after a restart
    func testAViewerCannotCloseAReviewWhoseTextTheDiskRefused() async throws {
        let (_, first, _) = try await openReview("notes.md", "one\ntwo\n")
        let reviews = ReviewRegistry.shared, id = first.review.id
        let target = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        let refusal = await store.moveReview(id, to: target.id)
        XCTAssertNil(refusal)
        let folder = try XCTUnwrap(reviews.directory).appendingPathComponent(id.uuidString), away = folder.appendingPathExtension("away")
        try FileManager.default.moveItem(at: folder, to: away)
        guard case .failure(.notSaved) = reviews.apply(.note(ReviewAnchor(), "typed"), to: id) else { return XCTFail("the disk took it") }

        XCTAssertNotNil(store.closeReview(id, .close))
        XCTAssertTrue(target.showsReview(id))

        try FileManager.default.moveItem(at: away, to: folder)
        XCTAssertNil(store.closeReview(id, .close))
        XCTAssertFalse(target.showsReview(id))
    }

    func testKeysWalkFromTheLinesIntoACardAndPick() async throws {
        let card = ReviewCard(id: "A1", kind: .question, text: "which?", anchor: ReviewAnchor(lines: ReviewLines(1, 1)),
                              options: [.init(label: "one"), .init(label: "two")])
        let (page, review, window) = try await openReview("notes.txt", "one\ntwo\n", cards: [card])
        XCTAssertTrue(window.makeFirstResponder(page.textView.body))
        for (key, code) in [("\u{F701}", UInt16(125)), ("j", 38), (" ", 49)] { try sendKey(key, keyCode: code, to: window) }
        XCTAssertEqual(draft(review)?.replies["A1"]?.picks, ["two"])
        try sendKey("j", keyCode: 38, to: window)
        try sendKey("\r", keyCode: 36, to: window)
        XCTAssertEqual(review.model.editor?.target, ReviewModel.Target.note(ReviewAnchor(lines: ReviewLines(2, 2))))
    }

    // regression: text selected in a card left its pane unfocused, and the font keys went to the other pane's terminal
    func testSelectingTextInACardSelectsItsPane() async throws {
        let card = ReviewCard(id: "A1", kind: .question, text: "which?", anchor: ReviewAnchor(lines: ReviewLines(1, 1)), options: [.init(label: "one")])
        store.toggleSplit(session.id)
        let (page, review, window) = try await openReview("notes.txt", "one\ntwo\n", cards: [card], pane: .right)
        session.splitFocused = false
        try await waitFor("the card draws") { self.texts(in: page.view).count == 2 }
        for text in texts(in: page.view) {
            session.splitFocused = false
            XCTAssertTrue(window.makeFirstResponder(text))
            XCTAssertTrue(session.splitFocused)
        }

        review.write(.card("A1"))
        try await waitFor("the editor takes the keyboard") { review.editorBox?.owns(window.firstResponder) == true }
        let editor = window.firstResponder
        XCTAssertTrue(window.makeFirstResponder(nil))
        session.splitFocused = false
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(session.splitFocused)
    }

    private func texts(in view: NSView) -> [NativeReviewTextView] {
        view.subviews.flatMap { ($0 as? NativeReviewTextView).map { [$0] } ?? texts(in: $0) }
    }

    private func doubleClick(_ view: NSView, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(NSPoint(x: 8, y: 8), to: nil), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 2, pressure: 1))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: false)
        view.mouseDown(with: try event(.leftMouseDown))
    }

    // regression: only a click on the document's own text took the keys from a question over one pane
    func testAPressAnywhereInAReviewTakesTheKeysFromAPanesQuestion() async throws {
        let card = ReviewCard(id: "A1", kind: .remark, text: "a remark", anchor: ReviewAnchor(lines: ReviewLines(1, 1)))
        store.toggleSplit(session.id)
        let (page, review, window) = try await openReview("notes.txt", "one\ntwo\n", cards: [card])
        try await waitFor("the card draws") { !self.texts(in: page.view).isEmpty }
        let text = try XCTUnwrap(texts(in: page.view).first)
        XCTAssertTrue(session.openAsk(PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                      paneIdentity: session.splitPaneIdentity))
        defer { session.cancelPendingAsk() }

        session.splitFocused = true
        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertTrue(session.splitFocused, "focus alone leaves the question its keys")
        try doubleClick(text, in: window)
        XCTAssertFalse(session.splitFocused)

        session.splitFocused = true
        session.scratchActive = true
        try doubleClick(text, in: window)
        XCTAssertTrue(session.splitFocused, "a question the scratch hides moves nothing")
        session.scratchActive = false

        review.write(.card("A1"))
        try await waitFor("the editor takes the keyboard") { review.editorBox?.owns(window.firstResponder) == true }
        XCTAssertTrue(session.splitFocused, "an editor that opens leaves the question its keys")
        try doubleClick(try XCTUnwrap(window.firstResponder as? AskTextView), in: window)
        XCTAssertFalse(session.splitFocused)

        session.splitFocused = true
        window.makeFirstResponder(nil)
        review.takeKeys()
        review.model.cancelEditor()
        XCTAssertFalse(session.splitFocused)
        XCTAssertTrue(window.firstResponder === page.textView.body, "a button that closes an unfocused editor leaves the keys in the page")

        session.splitFocused = true
        page.focusSearch()
        try await waitFor("Find takes the keyboard") { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        try await waitFor("Find selects the pane beside the question") { !self.session.splitFocused }
    }

    // regression: a click within a third of a second of a switch to the other pane lost the keyboard to that pane
    func testAPressInAReviewEndsAPaneSwitchStillSettling() async throws {
        let library = WindowLibrary(directory: directory.appendingPathComponent("library")), actions = AppActions(library: library)
        GhosttySurfaceView.actions = actions
        defer { GhosttySurfaceView.actions = nil }
        let card = ReviewCard(id: "A1", kind: .remark, text: "a remark", anchor: ReviewAnchor(lines: ReviewLines(1, 1)))
        store.toggleSplit(session.id)
        let (page, _, window) = try await openReview("notes.txt", "one\ntwo\n", cards: [card], pane: .right)
        try await waitFor("the card draws") { !self.texts(in: page.view).isEmpty }
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        defer { terminal.teardown(); terminal.removeFromSuperview() }
        window.contentView?.addSubview(terminal)
        session.surface = terminal

        for view in [page.textView.body, try XCTUnwrap(texts(in: page.view).first)] as [NSView] {
            session.splitFocused = false
            actions.focusSplitPane(session, wantSplit: false)
            XCTAssertTrue(window.firstResponder === terminal)
            let running = try XCTUnwrap(actions.focusGeneration[session.id])
            XCTAssertTrue(window.makeFirstResponder(view))
            try doubleClick(view, in: window)
            actions.focusSplitPane(session, wantSplit: false, attempt: 1, generation: running)
            XCTAssertTrue(window.firstResponder === view)
        }
    }

    // regression: a review with cards on an empty file ignored --fit
    func testAReviewOfAnEmptyFileFitsItsCards() async throws {
        let card = ReviewCard(id: "A1", kind: .question, text: "which?", options: [.init(label: "one")])
        _ = try await openReview("empty.txt", "", cards: [card], fit: true)
        XCTAssertNotNil(session.overlayPoints.height)
    }

    // an answer typed over a pick was refused with the pick still in it, and closing the editor lost the text
    func testATypedAnswerReplacesThePick() async throws {
        let card = ReviewCard(id: "A1", kind: .question, text: "which?", options: [.init(label: "one"), .init(label: "two")])
        let (_, review, _) = try await openReview("notes.txt", "one\ntwo\n", cards: [card])
        review.choose(0, of: card)
        review.write(.card("A1"))
        review.typed("neither")
        XCTAssertTrue(review.save())
        XCTAssertEqual(draft(review)?.replies["A1"], ReviewReply(text: "neither"))

        review.choose(0, of: card)
        review.write(.card("A1"))
        review.typed("neither")
        review.choose(0, of: card)
        XCTAssertEqual(draft(review)?.replies["A1"], ReviewReply(picks: ["one"]))
    }

    func testMarkdownLinesNameTheirSource() throws {
        let text = """
            ---
            title: x
            ---
            # Head

            first line
            second line

            - item
              more

            | a | b |
            |---|---|
            | c | d |

            ```go
            func one()

            func two()
            ```

            <details><summary>more</summary>

            inside

            </details>

            last

            mail a@b.com
            or c@d.com now
            """
        let laid = NativeMarkdown(NativeMarkdown.parse(text, positions: true), embedding: MarkdownEmbedding(), links: .none)
        let places = ReviewPlaces(blocks: laid.sources, source: text.components(separatedBy: "\n"))
        let shown = laid.plain.components(separatedBy: "\n")
        for (word, lines) in [("title", ReviewLines(2, 2)), ("Head", ReviewLines(4, 4)), ("first", ReviewLines(6, 7)), ("item", ReviewLines(9, 10)),
                              ("c", ReviewLines(14, 14)), ("func two", ReviewLines(19, 19)), ("inside", ReviewLines(24, 24)), ("last", ReviewLines(28, 28)),
                              ("mail", ReviewLines(30, 31))] {
            let line = try XCTUnwrap(shown.firstIndex { $0.contains(word) && (word != "c" || $0 == "c") }, word)
            XCTAssertEqual(places.anchor(at: line)?.lines, lines, word)
        }
        let blank = try XCTUnwrap(shown.firstIndex { $0.contains("func two") }) - 1
        XCTAssertNil(places.anchor(at: blank), "a note is refused on a blank line")
    }

    // the text view gives no spacing after a last line without a line break, so a card there would cover it
    func testCardsUnderTheLastLineAndATableRowCoverNoText() async throws {
        func card(_ line: Int) -> ReviewCard {
            ReviewCard(id: "A1", kind: .remark, text: "a remark\non two lines", anchor: ReviewAnchor(lines: ReviewLines(line, line)))
        }
        for (name, text, line, shown) in [("notes.txt", "one\ntwo", 2, 1), ("table.md", "| a | b |\n|---|---|\n| c | d |\n| e | f |\n\nafter\n", 3, 3)] {
            let (page, _, _) = try await openReview(name, text, cards: [card(line)])
            let view = page.textView
            let frame = try XCTUnwrap(view.cards?.frame(of: .card("A1")))
            XCTAssertGreaterThan(frame.height, 20)
            XCTAssertGreaterThanOrEqual(frame.minY, view.rowBottom(shown), name)
            if shown + 1 < view.lines.lineCount { XCTAssertGreaterThanOrEqual(view.rowTop(shown + 1), frame.maxY, name) }
            XCTAssertLessThanOrEqual(frame.maxY, view.body.frame.maxY, name)
            XCTAssertNil(store.endReview(try XCTUnwrap(page.review).review.id, .cancelled, by: .control))
        }
    }
}
