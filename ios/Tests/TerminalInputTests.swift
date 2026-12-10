import Foundation
import Testing
@testable import agterm

@MainActor
struct TerminalInputTests {
    private func input(_ terminal: VTerminal, _ writes: Box) -> TerminalInput {
        let input = TerminalInput { terminal }
        input.send = { writes.items.append(String(decoding: $0, as: UTF8.self)) }
        return input
    }

    final class Box {
        var items: [String] = []
    }

    @Test(arguments: [("hello", ["hello"]), ("hello\n", ["hello", "\r"]), ("a\nb", ["a", "\r", "b"]), ("\n\n", ["\r", "\r"]),
                      ("", [])])
    func textAndItsReturnAreNeverOneWrite(text: String, writes: [String]) {
        #expect(TerminalInput.writes(text, enter: Data("\r".utf8)).map { String(decoding: $0, as: UTF8.self) } == writes)
    }

    @Test func eachKeyIsItsOwnWrite() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)

        input.insert(String(repeating: "x", count: 300) + "\n")
        input.key(.up)

        #expect(writes.items == [String(repeating: "x", count: 300), "\r", "\u{1b}[A"])
    }

    @Test func ctrlLatchesForOneLetterOnly() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)

        input.ctrlLatched = true
        input.insert("c")
        input.insert("c")

        #expect(writes.items == ["\u{3}", "c"])
        #expect(!input.ctrlLatched)
    }

    @Test(arguments: [("c", "\u{3}"), ("C", "\u{3}"), ("с", "с"), ("é", "é")])
    func aLatchedCtrlChordsOnlyASCIILettersAndTypesAnyOtherLetter(letter: String, sent: String) {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)

        input.ctrlLatched = true
        input.insert(letter)

        #expect(writes.items == [sent])
        #expect(!input.ctrlLatched)
    }

    @Test func theLatchReportsOnlyAnActualChange() {
        let input = TerminalInput { nil }
        var changes = 0
        input.latchChanged = { changes += 1 }

        input.ctrlLatched = false
        input.ctrlLatched = true
        input.ctrlLatched = true
        input.ctrlLatched = false

        #expect(changes == 2)
    }

    @Test func nothingIsSentOrKeptWhileInputIsClosed() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)
        let send = input.send
        input.send = nil

        input.insert("lost\n")
        #expect(input.paste("lost") == .closed)
        input.send = send
        input.insert("kept")

        #expect(writes.items == ["kept"])
    }

    @Test func anUnsafePasteSendsNothingAndSaysSo() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)

        #expect(input.paste("ls\nrm x") == .refused)
        #expect(writes.items.isEmpty)
    }

    @Test func linesPastedIntoAProgramThatAskedForAPasteGoOutAsOnePaste() {
        let writes = Box()
        let terminal = VTerminal(cols: 20, rows: 5)
        terminal.feed(Data("\u{1b}[?2004h".utf8))
        let input = input(terminal, writes)

        #expect(input.paste("one\ntwo") == .sent)
        #expect(writes.items == ["\u{1b}[200~one\ntwo\u{1b}[201~"])
    }

    @Test func aPasteOnOneLineIsSent() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)

        #expect(input.paste("ls -la") == .sent)
        #expect(writes.items == ["ls -la"])
    }

    @Test func aDragTheProgramTakesGoesOutAsAGestureAndOneItLeavesStaysLocal() {
        let terminal = VTerminal(cols: 20, rows: 5)
        let typed = Box()
        let gestures = Box()
        let input = input(terminal, typed)
        input.gesture = { gestures.items.append(String(decoding: $0, as: UTF8.self)) }
        let cell = TerminalSelection.Point(x: 0, y: 0)

        #expect(!input.scroll(-1, at: cell))
        terminal.feed(Data("\u{1b}[?1049h".utf8))
        #expect(input.scroll(-1, at: cell))

        #expect(gestures.items == ["\u{1b}[A"])
        #expect(typed.items.isEmpty)
    }

    @Test func aSwallowedWheelStillOwnsTheDragAndAClosedInputLeavesItLocal() {
        let terminal = VTerminal(cols: 20, rows: 5)
        terminal.feed(Data("\u{1b}[?1049h\u{1b}[?9h".utf8))
        let gestures = Box()
        let input = TerminalInput { terminal }
        let cell = TerminalSelection.Point(x: 0, y: 0)

        #expect(!input.scroll(-1, at: cell))
        input.gesture = { gestures.items.append(String(decoding: $0, as: UTF8.self)) }
        #expect(input.scroll(-1, at: cell))
        #expect(gestures.items.isEmpty)
    }
}
