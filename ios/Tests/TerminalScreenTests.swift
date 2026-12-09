import Foundation
import Testing
@testable import agterm

@MainActor
struct TerminalScreenTests {
    @Test func aResetStartsAFreshTerminalAtTheGridAndKeepsTheCallbacks() {
        let screen = TerminalScreen()
        var titles: [String] = []
        var replies = 0
        screen.titles = { titles.append($0) }
        screen.replies = { _ in replies += 1 }
        screen.feed(Data("old".utf8))

        screen.reset(cols: 30, rows: 10)
        screen.feed(Data("\u{1b}]2;new\u{7}\u{1b}[c".utf8))

        #expect(screen.terminal.cols == 30)
        #expect(screen.terminal.rows == 10)
        #expect(!TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 29, y: 9)).text(in: screen.terminal.frame()).contains("old"))
        #expect(titles == ["new"])
        #expect(replies == 1)
    }

    @Test func inputReachesThePaneOnlyWhileOpen() {
        let screen = TerminalScreen()
        var writes: [String] = []

        screen.input.insert("dropped")
        screen.openInput(typed: { writes.append(String(decoding: $0, as: UTF8.self)) }, gesture: { _ in })
        screen.input.insert("sent")
        screen.input.ctrlLatched = true
        screen.closeInput()
        screen.input.insert("dropped")

        #expect(writes == ["sent"])
        #expect(!screen.open)
        #expect(!screen.input.ctrlLatched)
    }

    @Test func closingInputHandsADragBackToTheLocalScrollback() {
        let screen = TerminalScreen()
        screen.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))
        var gestures: [String] = []
        let cell = TerminalSelection.Point(x: 0, y: 0)

        screen.openInput(typed: { _ in }, gesture: { gestures.append(String(decoding: $0, as: UTF8.self)) })
        #expect(screen.input.scroll(-1, at: cell))
        screen.closeInput()
        #expect(!screen.input.scroll(-1, at: cell))

        #expect(gestures == ["\u{1b}[<64;1;1M"])
    }

    @Test func typingReturnsTheViewportToTheBottom() {
        let screen = TerminalScreen(cols: 10, rows: 3)
        screen.feed(Data((1...20).map { "line\($0)" }.joined(separator: "\r\n").utf8))
        screen.openInput(typed: { _ in }, gesture: { _ in })
        screen.terminal.scroll(-10)
        #expect(screen.terminal.frame().cells[2].map(\.text).joined() != "line20")

        screen.input.insert("x")

        #expect(screen.terminal.frame().cells[2].map(\.text).joined().hasPrefix("line20"))
    }

    @Test func aRefusedPasteIsReported() {
        let screen = TerminalScreen()
        screen.openInput(typed: { _ in }, gesture: { _ in })

        screen.input.paste("a\nb")

        #expect(screen.pasteRefused)
    }

    @Test func aDragSentToTheProgramLeavesTheViewportWhereItIs() {
        let screen = TerminalScreen(cols: 10, rows: 3)
        screen.feed(Data((1...20).map { "line\($0)" }.joined(separator: "\r\n").utf8))
        var gestures: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { gestures.append($0) })
        screen.terminal.scroll(-10)
        screen.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))

        #expect(screen.input.scroll(-1, at: TerminalSelection.Point(x: 0, y: 0)))

        #expect(gestures.count == 1)
        #expect(!screen.terminal.frame().cells[2].map(\.text).joined().hasPrefix("line20"))
    }
}
