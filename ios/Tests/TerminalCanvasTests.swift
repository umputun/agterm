import agtermCore
import Foundation
import Testing
import UIKit
@testable import agterm

@MainActor
struct TerminalCanvasTests {
    @Test func aSelectionOutsideAShrunkGridDrawsWithoutTrapping() {
        let terminal = VTerminal(cols: 10, rows: 20)
        let canvas = TerminalCanvas()
        canvas.terminal = terminal
        canvas.place(in: CGSize(width: canvas.cell.width * 10, height: canvas.cell.height * 20))
        canvas.select(TerminalSelection(anchor: .init(x: 1, y: 18), end: .init(x: 5, y: 19)))
        terminal.resize(cols: 10, rows: 4)
        canvas.place(in: CGSize(width: 100, height: 60))

        _ = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }

        #expect(canvas.selection == nil)
    }

    @Test func whatIsHighlightedIsWhatCopyTakesWhileOutputMovesOrReplacesIt() {
        let screen = TerminalScreen(cols: 10, rows: 4)
        screen.feed(Data("one\r\ntwo\r\nsix\r\nend".utf8))
        let canvas = TerminalCanvas()
        canvas.terminal = screen.terminal
        canvas.place(in: CGSize(width: canvas.cell.width * 10, height: canvas.cell.height * 4))
        canvas.select(screen.terminal.word(at: .init(x: 1, y: 2)))

        screen.feed(Data("\r\nnew".utf8))
        #expect(canvas.current() == TerminalSelection(anchor: .init(x: 0, y: 1), end: .init(x: 2, y: 1)))
        #expect(canvas.selectedText == "six")

        screen.feed(Data("\u{1b}[2;1Hten".utf8))
        #expect(canvas.current() == nil)

        canvas.select(screen.terminal.word(at: .init(x: 1, y: 0)))
        screen.feed(Data("\u{1b}[4;1H\r\n".utf8))
        #expect(canvas.current() == nil)
        screen.terminal.scroll(-1)
        #expect(canvas.current() == nil)
    }

    @Test(arguments: [
        (String(repeating: "1", count: 15) + " https://a.io/x next", CGPoint(x: 0, y: 1), (1, 1), (0, 1), (9, 1)),
        (String(repeating: " ", count: 8) + "https://a.io/x next", CGPoint(x: 5.5, y: 0), (9, 0), (8, 0), (19, 0))])
    func aLinkPartlyOutOfViewKeepsItsVisiblePart(text: String, origin: CGPoint, at cell: (Int, Int),
                                                 from: (Int, Int), to: (Int, Int)) throws {
        let terminal = VTerminal(cols: 20, rows: 4)
        terminal.feed(Data(text.utf8))
        let canvas = TerminalCanvas()
        canvas.terminal = terminal
        canvas.pans = true
        canvas.origin = CGPoint(x: origin.x * canvas.cell.width, y: origin.y * canvas.cell.height)
        canvas.place(in: CGSize(width: canvas.cell.width * (20 - origin.x), height: canvas.cell.height * 3))

        let link = try #require(TerminalLink.selection(at: .init(x: cell.0, y: cell.1), of: terminal))
        let shown = try #require(canvas.clipped(link))
        #expect(shown == TerminalSelection(anchor: .init(x: from.0, y: from.1), end: .init(x: to.0, y: to.1)))
        #expect(TerminalLink.url(in: shown, of: terminal)?.absoluteString == "https://a.io/x")
    }

    // text a program colored for a light terminal was drawn black on the phone's black
    @Test func programColorsStayVisibleInThePhonesOwnLookOnly() throws {
        let screen = TerminalScreen(cols: 4, rows: 1)
        screen.feed(Data("\u{1b}[?25l\u{1b}[38;2;0;0;0mMMMM".utf8))
        #expect(try brightest(screen) > 0x80)

        screen.feed(Data("\r\u{1b}[48;2;0;0;0mMMMM".utf8))
        #expect(try brightest(screen) == 0)

        screen.feed(Data("\r\u{1b}[49mMMMM".utf8))
        screen.appearance = PresentationAppearance(foreground: "#ffffff", background: "#000000", cursor: nil, palette: [], cursorStyle: nil,
                                                   cursorBlink: nil)
        #expect(try brightest(screen) == 0)
    }

    // the phone's palette draws colors 7 and 8 in one gray
    @Test func onlyTextSentInItsBackgroundsOwnColorIsHidden() {
        let screen = TerminalScreen(cols: 2, rows: 1)
        screen.feed(Data("\u{1b}[37;100mA\u{1b}[90;100mB".utf8))
        let cells = screen.terminal.frame().cells[0]
        #expect(cells[0].fg == cells[0].bg)
        #expect(cells.map(\.blended) == [false, true])
    }

    @Test func aPannedGridFollowsTheCursorAboveTheKeyboardAndHitsTheCellUnderTheFinger() {
        let screen = TerminalScreen(cols: 200, rows: 50)
        screen.feed(Data("\u{1b}[50;190H".utf8))
        let canvas = TerminalCanvas()
        canvas.terminal = screen.terminal
        canvas.place(in: CGSize(width: canvas.cell.width * 40, height: canvas.cell.height * 20))
        canvas.pans = true
        canvas.visibleHeight = canvas.cell.height * 10
        canvas.follows = true

        _ = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }

        #expect(canvas.point(at: CGPoint(x: canvas.bounds.width + canvas.cell.width, y: canvas.cell.height * 11 - 1)) == .init(x: 189, y: 49))
        #expect(canvas.point(at: CGPoint(x: -canvas.cell.width, y: canvas.cell.height)) == .init(x: 150, y: 40))
    }

    private static let placeholderCells = "\u{1b}[38;2;0;0;42m\r\n \u{10EEEE}\u{305}\u{305}\u{10EEEE}\u{305}\u{30D}\r\n \u{10EEEE}\u{30D}\u{305}\u{10EEEE}\u{30D}\u{30D}\u{1b}[39m"

    private func place(_ png: Data) -> String { "\u{1b}_Ga=T,U=1,q=2,f=100,i=42,c=2,r=2;\(png.base64EncodedString())\u{1b}\\" }

    private func color(_ screen: TerminalScreen, x: CGFloat, row: CGFloat) throws -> [UInt8] {
        let canvas = TerminalCanvas()
        canvas.terminal = screen.terminal
        canvas.place(in: CGSize(width: canvas.cell.width * 4, height: canvas.cell.height * 4))
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // the canvas starts one row above the grid
        context.draw(try #require(image.cgImage), in: CGRect(x: -x * canvas.cell.width, y: (row + 1) * canvas.cell.height - canvas.bounds.height,
                                                             width: canvas.bounds.width, height: canvas.bounds.height))
        return Array(pixel[0..<3])
    }

    @Test func anInlineImageFillsItsPlaceholderCellsUpright() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let quarters = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 32), format: format).pngData { context in
            for (color, x, y) in [(UIColor.red, 0, 0), (.green, 8, 0), (.blue, 0, 16), (.white, 8, 16)] {
                color.setFill()
                context.fill(CGRect(x: x, y: y, width: 8, height: 16))
            }
        }
        let screen = TerminalScreen(cols: 4, rows: 4)
        screen.feed(Data("\u{1b}[?25l\(place(quarters))\(Self.placeholderCells)".utf8))

        #expect(try color(screen, x: 1.5, row: 1.5) == [255, 0, 0])
        #expect(try color(screen, x: 2.5, row: 1.5) == [0, 255, 0])
        #expect(try color(screen, x: 1.5, row: 2.5) == [0, 0, 255])
        #expect(try color(screen, x: 2.5, row: 2.5) == [255, 255, 255])
        #expect(try color(screen, x: 0.5, row: 1.5) == [0, 0, 0])
        // one draw, not one for each cell row
        #expect(screen.terminal.frame().images.map(\.rect) == [CGRect(x: 1, y: 1, width: 2, height: 2)])
    }

    // Claude Code's Jump to bottom covers part of one row of an image while it scrolls
    @Test func textOverPartOfAnImagesRowLeavesTheRestOfTheImage() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let red = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 32), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 32))
        }
        let screen = TerminalScreen(cols: 4, rows: 4)
        screen.feed(Data("\u{1b}[?25l\(place(red))\(Self.placeholderCells)\u{1b}[3;3H ".utf8))

        #expect(screen.terminal.frame().images.map(\.rect) == [CGRect(x: 1, y: 1, width: 2, height: 1), CGRect(x: 1, y: 2, width: 1, height: 1)])
        #expect(try color(screen, x: 2.5, row: 1.5) == [255, 0, 0])
        #expect(try color(screen, x: 1.5, row: 2.5) == [255, 0, 0])
        #expect(try color(screen, x: 2.5, row: 2.5) == [0, 0, 0])
    }

    @Test func placeholderCellsWithoutTheirImageDrawNothing() throws {
        let screen = TerminalScreen(cols: 4, rows: 4)
        screen.feed(Data("\u{1b}[?25l\(place(Data("not a png".utf8)))\(Self.placeholderCells)".utf8))

        #expect(try brightest(screen, rows: 4) == 0)
        #expect(screen.terminal.frame().images.isEmpty)
    }

    private func brightest(_ screen: TerminalScreen, rows: CGFloat = 1) throws -> UInt8 {
        let canvas = TerminalCanvas()
        canvas.terminal = screen.terminal
        canvas.place(in: CGSize(width: canvas.cell.width * 4, height: canvas.cell.height * rows))
        let (width, height) = (Int(canvas.bounds.width), Int(canvas.bounds.height))
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(pixels.max())
    }
}
