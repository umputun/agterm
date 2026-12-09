import Foundation
import Testing
@testable import agterm

struct VTerminalTests {
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test(arguments: [(PaneKey.up, "\u{1b}[A", "\u{1b}OA"), (.down, "\u{1b}[B", "\u{1b}OB"),
                      (.right, "\u{1b}[C", "\u{1b}OC"), (.left, "\u{1b}[D", "\u{1b}OD")])
    func arrowsFollowTheCursorKeysMode(key: PaneKey, normal: String, application: String) {
        let terminal = VTerminal(cols: 20, rows: 5)
        #expect(text(terminal.encode(key)) == normal)

        terminal.feed(Data("\u{1b}[?1h".utf8))

        #expect(text(terminal.encode(key)) == application)
    }

    @Test(arguments: [(PaneKey.enter, "\r"), (.backspace, "\u{7f}"), (.escape, "\u{1b}"), (.tab, "\t"),
                      (.shiftTab, "\u{1b}[Z"), (.ctrl("c"), "\u{3}"), (.ctrl("A"), "\u{1}"), (.ctrl("1"), "")])
    func keysEncodeAsAGhosttyTerminalSendsThem(key: PaneKey, bytes: String) {
        #expect(text(VTerminal(cols: 20, rows: 5).encode(key)) == bytes)
    }

    @Test func aPlainPasteWithALineBreakIsRefusedAndOneLineGoesAsIs() {
        let terminal = VTerminal(cols: 20, rows: 5)

        #expect(terminal.paste("rm -rf /tmp/x\nls") == nil)
        #expect(terminal.paste("one\rline") == nil)
        #expect(terminal.paste("echo hi").map(text) == "echo hi")
    }

    @Test func aBracketedPasteKeepsItsLinesInsideTheBracketsWithNoReturnAdded() {
        let terminal = VTerminal(cols: 20, rows: 5)
        terminal.feed(Data("\u{1b}[?2004h".utf8))

        #expect(terminal.bracketedPaste)
        #expect(terminal.paste("one\ntwo").map(text) == "\u{1b}[200~one\ntwo\u{1b}[201~")
    }

    @Test func titlesArriveOneByOneInParseOrderEvenInOneChunkOrSplitAcrossTwo() {
        let terminal = VTerminal(cols: 20, rows: 5)
        var titles: [String] = []
        terminal.onTitle = { titles.append($0) }

        terminal.feed(Data("\u{1b}]2;zmx-role;n:follower:1\u{7}\u{1b}]2;zmx-role;n:leader:2\u{7}".utf8))
        terminal.feed(Data("\u{1b}]2;split".utf8))
        terminal.feed(Data(" title\u{1b}\\".utf8))

        #expect(titles == ["zmx-role;n:follower:1", "zmx-role;n:leader:2", "split title"])
    }

    @Test func repliesGoOnlyWhereTheyAreSentAndNowhereWithout() {
        let terminal = VTerminal(cols: 20, rows: 5)
        terminal.feed(Data("\u{1b}[c".utf8))
        var replies: [Data] = []
        terminal.onReply = { replies.append($0) }

        terminal.feed(Data("\u{1b}[c".utf8))
        terminal.onReply = nil
        terminal.feed(Data("\u{1b}[c".utf8))

        #expect(replies.count == 1)
        #expect(text(replies[0]).hasPrefix("\u{1b}[?"))
    }

    @Test func sizeReportsUseTheCellTheWheelUses() {
        let terminal = VTerminal(cols: 20, rows: 5)
        var replies: [String] = []
        terminal.onReply = { replies.append(String(decoding: $0, as: UTF8.self)) }

        terminal.feed(Data("\u{1b}[14t\u{1b}[16t\u{1b}[18t\u{1b}[?2048h".utf8))
        terminal.resize(cols: 30, rows: 4)

        #expect(replies == ["\u{1b}[4;80;160t", "\u{1b}[6;16;8t", "\u{1b}[8;5;20t", "\u{1b}[48;5;20;80;160t", "\u{1b}[48;4;30;64;240t"])
    }

    @Test func concealedCellsAreMarkedUntilTheReset() {
        let terminal = VTerminal(cols: 20, rows: 2)

        terminal.feed(Data("\u{1b}[8mhid\u{1b}[28mshow".utf8))
        let row = terminal.frame().cells[0]

        #expect(row[0...2].filter { !$0.invisible }.isEmpty)
        #expect(!row[3].invisible)
    }

    @Test func theAlternateScreenIsReported() {
        let terminal = VTerminal(cols: 20, rows: 5)
        #expect(!terminal.alternateScreen)

        terminal.feed(Data("\u{1b}[?1049h".utf8))
        #expect(terminal.alternateScreen)
        terminal.feed(Data("\u{1b}[?1049l".utf8))
        #expect(!terminal.alternateScreen)
    }

    @Test func aFrameHoldsTheTextStylesSoftWrapsAndCursor() {
        let terminal = VTerminal(cols: 5, rows: 3)

        terminal.feed(Data("\u{1b}[2mab\u{1b}[0mcdefg".utf8))
        let frame = terminal.frame()

        #expect(frame.cells[0].map(\.text).joined() == "abcde")
        #expect(frame.cells[0][0].faint)
        #expect(!frame.cells[0][2].faint)
        #expect(frame.wraps[0])
        #expect(!frame.wraps[1])
        #expect(frame.cursor == VTFrame.Cursor(x: 2, y: 1))
    }

    private func terminal(_ modes: String) -> VTerminal {
        let terminal = VTerminal(cols: 20, rows: 5)
        terminal.feed(Data(modes.utf8))
        return terminal
    }

    @Test func aDragUnderMouseTrackingIsOneWheelPressPerRowAtTheTouchedCellEvenWithAlternateScroll() {
        let tracked = terminal("\u{1b}[?1049h\u{1b}[?1007h\u{1b}[?1000h\u{1b}[?1006h")
        let cell = TerminalSelection.Point(x: 3, y: 1)

        #expect(tracked.scrollInput(-2, at: cell).map(text) == "\u{1b}[<64;4;2M\u{1b}[<64;4;2M")
        #expect(tracked.scrollInput(1, at: cell).map(text) == "\u{1b}[<65;4;2M")
    }

    @Test func aPixelReportPlacesTheWheelInsideTheTouchedCellOfTheTerminalsOwnCellSize() {
        let tracked = terminal("\u{1b}[?1000h\u{1b}[?1016h")

        #expect(tracked.scrollInput(-1, at: TerminalSelection.Point(x: 3, y: 1)).map(text) == "\u{1b}[<64;28;24M")
    }

    @Test func aWheelTheTrackingModeCannotReportIsSwallowedRatherThanScrolledLocally() {
        let x10 = terminal("\u{1b}[?1049h\u{1b}[?9h")

        #expect(x10.scrollInput(-1, at: TerminalSelection.Point(x: 0, y: 0)) == Data())
    }

    @Test func theAlternateScreenWithoutTrackingTakesArrowsThatFollowTheCursorKeysMode() {
        let alternate = terminal("\u{1b}[?1049h")
        let cell = TerminalSelection.Point(x: 0, y: 0)

        #expect(alternate.scrollInput(-2, at: cell).map(text) == "\u{1b}[A\u{1b}[A")
        #expect(alternate.scrollInput(1, at: cell).map(text) == "\u{1b}[B")
        alternate.feed(Data("\u{1b}[?1h".utf8))
        #expect(alternate.scrollInput(-1, at: cell).map(text) == "\u{1b}OA")
    }

    @Test(arguments: ["", "\u{1b}[?1049h\u{1b}[?1007l"])
    func withoutTrackingOrAlternateScrollTheDragStaysLocal(modes: String) {
        #expect(terminal(modes).scrollInput(-1, at: TerminalSelection.Point(x: 0, y: 0)) == nil)
    }
}
