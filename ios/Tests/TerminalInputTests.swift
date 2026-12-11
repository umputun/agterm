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

    @Test(arguments: [("c", "\u{3}"), ("C", "\u{3}"), ("с", "с"), ("é", "é")])
    func aLatchedCtrlChordsOnlyASCIILettersAndTypesAnyOtherLetter(letter: String, sent: String) {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)

        input.ctrlLatched = true
        input.insert(letter)

        #expect(writes.items == [sent])
        #expect(!input.ctrlLatched)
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
}
