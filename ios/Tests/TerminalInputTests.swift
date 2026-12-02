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

    @Test func nothingIsSentOrKeptWhileInputIsClosed() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)
        let send = input.send
        input.send = nil

        input.insert("lost\n")
        input.paste("lost")
        input.send = send
        input.insert("kept")

        #expect(writes.items == ["kept"])
    }

    @Test func anUnsafePasteSendsNothingAndSaysSo() {
        let writes = Box()
        let input = input(VTerminal(cols: 20, rows: 5), writes)
        var refusals = 0
        input.refused = { refusals += 1 }

        input.paste("ls\nrm x")

        #expect(writes.items.isEmpty)
        #expect(refusals == 1)
    }
}
