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
        canvas.selection = TerminalSelection(anchor: .init(x: 1, y: 18), end: .init(x: 5, y: 19))
        terminal.resize(cols: 10, rows: 4)
        canvas.place(in: CGSize(width: 100, height: 60))

        _ = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }

        #expect(canvas.selection?.spans(cols: 10, rows: 4).isEmpty == true)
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

        #expect(canvas.point(at: CGPoint(x: canvas.bounds.width - 1, y: canvas.cell.height * 11 - 1)) == .init(x: 189, y: 49))
        #expect(canvas.point(at: CGPoint(x: 0, y: canvas.cell.height)) == .init(x: 150, y: 40))
    }

    private func brightest(_ screen: TerminalScreen) throws -> UInt8 {
        let canvas = TerminalCanvas()
        canvas.terminal = screen.terminal
        canvas.place(in: CGSize(width: canvas.cell.width * 4, height: canvas.cell.height))
        let (width, height) = (Int(canvas.bounds.width), Int(canvas.bounds.height))
        let image = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(try #require(image.cgImage), in: CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(pixels.max())
    }
}
