import Foundation
import Testing
@testable import agterm

struct VTerminalTests {
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func titlesArriveOneByOneInParseOrderEvenInOneChunkOrSplitAcrossTwo() {
        let terminal = VTerminal(cols: 20, rows: 5)
        var titles: [String] = []
        terminal.onTitle = { titles.append($0) }

        terminal.feed(Data("\u{1b}]2;zmx-role;n:follower:1\u{7}\u{1b}]2;zmx-role;n:leader:2\u{7}".utf8))
        terminal.feed(Data("\u{1b}]2;split".utf8))
        terminal.feed(Data(" title\u{1b}\\".utf8))

        #expect(titles == ["zmx-role;n:follower:1", "zmx-role;n:leader:2", "split title"])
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
}
