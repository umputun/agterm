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

    private func link(_ from: (Int, Int), _ to: (Int, Int)? = nil, in terminal: VTerminal) -> String? {
        let end = to ?? from
        return TerminalLink.url(in: TerminalSelection(anchor: .init(x: from.0, y: from.1), end: .init(x: end.0, y: end.1)), of: terminal)?.absoluteString
    }

    @Test(arguments: [
        ("(https://a.io/x): then", 1, 0, "https://a.io/x"),
        ("https://a.io/w(b).", 0, 0, "https://a.io/w(b)"),
        ("see https://a.io/long/path?q=1, ok", 2, 1, "https://a.io/long/path?q=1"),
        ("https://a.io, https://b.io", 1, 1, "https://b.io"),
        ("файл https://a.io/я", 18, 0, "https://a.io/%D1%8F"),
        ("`https://a.io/path`", 3, 0, "https://a.io/path"),
        ("{\\\"u\\\":\\\"https://a.io/x\\\"}", 12, 0, "https://a.io/x"),
        ("|https://a.io/x|2|", 3, 0, "https://a.io/x"),
        ("https://a.io/x。次", 3, 0, "https://a.io/x"),
        ("（https://a.io/々）", 3, 0, "https://a.io/%E3%80%85"),
        ("https://a.io/x,https://b.io/y", 17, 0, "https://b.io/y"),
        ("https://a.io/x,https://b.io/y", 3, 0, "https://a.io/x"),
        ("['https://a.io/x','https://b.io/y']", 7, 1, "https://b.io/y"),
        ("https://a.io/x,y", 3, 0, "https://a.io/x,y"),
        ("https://a.io/x...", 3, 0, "https://a.io/x"),
        ("https://a.io/x…", 3, 0, nil),
        ("https://a.io/…/x", 3, 0, nil),
        ("http://[::1]:65535/", 3, 0, "http://[::1]:65535/"),
        ("http://localhost:65536", 3, 0, nil),
        ("http://a:99999999999999999999/", 3, 0, nil),
        ("(https://a.io/x): then", 0, 0, nil),
        ("(https://a.io/x): then", 15, 0, nil),
        ("a.io/x and more", 2, 0, nil),
    ])
    func aSelectionInAPrintedAddressFindsAllOfItAndNoneOfTheSentence(text: String, x: Int, y: Int, address: String?) {
        #expect(link((x, y), in: terminal(text)) == address)
    }

    @Test(arguments: [("go https://a.io/x.", (6, 0), (3, 0), (16, 0)), ("(https://a.io/long/path) end", (2, 1), (1, 0), (2, 1)),
                      ("\u{1b}]8;;https://b.io\u{1b}\\pull 12\u{1b}]8;;\u{1b}\\ open", (1, 0), (0, 0), (6, 0))])
    func aLinkIsSelectedWholeWithoutTheSentenceAroundIt(text: String, at cell: (Int, Int), from: (Int, Int), to: (Int, Int)) {
        let found = TerminalLink.selection(at: .init(x: cell.0, y: cell.1), of: terminal(text))
        #expect(found == TerminalSelection(anchor: .init(x: from.0, y: from.1), end: .init(x: to.0, y: to.1)))
    }

    @Test func aSelectionIsOfferedALinkOnlyWhileAllOfItIsInOne() {
        let shown = terminal("https://a.io https://b.io/long")

        #expect(link((2, 0), (11, 0), in: shown) == "https://a.io")
        #expect(link((13, 0), (6, 1), in: shown) == "https://b.io/long")
        #expect(link((2, 0), (15, 0), in: shown) == nil)
        #expect(link((2, 0), (12, 0), in: shown) == "https://a.io")
        #expect(link((12, 0), in: shown) == nil)
        #expect(link((0, 3), in: shown) == nil)
    }

    @Test func everyRowOfALinkAProgramWrappedItselfHoldsTheWholeAddress() {
        let open = "\u{1b}]8;id=1;https://a.io/one/two/three\u{1b}\\", close = "\u{1b}]8;;\u{1b}\\"
        let wrapped = terminal("\(open)https://a.io/one/\(close)\r\n  \(open)two/three\(close) end")

        #expect(link((3, 0), (4, 1), in: wrapped) == "https://a.io/one/two/three")
        #expect(link((4, 1), in: wrapped) == "https://a.io/one/two/three")
        #expect(link((4, 1), (13, 1), in: wrapped) == nil)
    }

    // cut at the last row on screen, https://example.com.au read as https://example.com
    @Test func anAddressWrappedOffTheScreenIsReadWholeOrNotOffered() {
        let below = terminal("a\r\nb\r\nc\r\nd\r\nhttps://example.com.au/path\r\n1\r\n2")
        below.scroll(-3)
        #expect(link((3, 4), in: below) == "https://example.com.au/path")
        let above = terminal("https://example.com.au/path\r\n1\r\n2\r\n3\r\n4")
        above.scroll(-2)
        #expect(link((3, 1), in: above) == "https://example.com.au/path")

        let pushedOff = terminal("\u{1b}[4;1Hhttps://example.com.au/path\u{1b}[T")
        #expect(link((3, 4), in: pushedOff) == nil)

        // less and git log scroll back by inserting a line at the top, which unwraps every row it moves
        let moved = terminal("https://example.com.au/path\u{1b}[H\u{1b}M")
        #expect(link((3, 1), in: moved) == nil)
    }

    @Test func aWideGlyphThatWrapsLeavesNoBlankInTheAddressOrInCopiedText() {
        let shown = terminal("https://a.io/abcdef漢/x")

        #expect(link((3, 0), in: shown) == "https://a.io/abcdef%E6%BC%A2/x")
        #expect(link((1, 1), in: shown) == "https://a.io/abcdef%E6%BC%A2/x")
        #expect(TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 3, y: 1)).text(in: shown.frame()) == "https://a.io/abcdef漢/x")
    }

    @Test(arguments: ["file:///etc/hosts", "tel:123", "agterm://pair"])
    func aLinkToAnythingButAWebOrMailAddressIsNotOffered(address: String) {
        #expect(link((0, 0), in: terminal("\u{1b}]8;;\(address)\u{1b}\\https://a.io")) == nil)
    }
}
