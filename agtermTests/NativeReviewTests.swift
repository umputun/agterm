import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class NativeReviewTests: HtmlPageTestCase {
    private func openReview(_ name: String, _ text: String, cards: [ReviewCard] = []) async throws -> (NativeTextPage, NativeReview, NSWindow) {
        let review = Review(title: name, path: name, kind: .document, cards: cards)
        let source = ReviewSource(review: review, text: text, content: ReviewSource.content(text, of: review))
        _ = try store.openReview(source, in: session.id, pane: nil).get()
        let page = try XCTUnwrap(registry.page(for: try XCTUnwrap(current), store: store) as? NativeTextPage)
        let window = try host(page.view)
        try await waitFor("the page loads") { self.current?.loadState == .loaded }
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
        try sendKey("\r", keyCode: 36, modifiers: .command, to: window)
        XCTAssertEqual(draft(review)?.notes, [ReviewNote(anchor: ReviewAnchor(lines: ReviewLines(2, 2)), text: "jw")])
        XCTAssertTrue(window.firstResponder === page.textView.body)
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
            """
        let laid = NativeMarkdown(NativeMarkdown.parse(text, positions: true), embedding: MarkdownEmbedding(), links: false)
        let places = ReviewPlaces(blocks: laid.sources, source: text.components(separatedBy: "\n"))
        let shown = laid.plain.components(separatedBy: "\n")
        for (word, lines) in [("title", ReviewLines(2, 2)), ("Head", ReviewLines(4, 4)), ("first", ReviewLines(6, 7)), ("item", ReviewLines(9, 10)),
                              ("c", ReviewLines(14, 14)), ("func two", ReviewLines(19, 19)), ("inside", ReviewLines(24, 24)), ("last", ReviewLines(28, 28))] {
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
