import Foundation
import Testing
import UIKit.UIGestureRecognizerSubclass
@testable import agterm

@MainActor
struct TerminalViewTests {
    @Test func theHostReportsAGridOnlyForARealSizeAndOnlyWhenItChanges() {
        let host = TerminalHost()
        var grids: [String] = []
        host.grid = { grids.append("\($0)x\($1)") }

        host.frame = CGRect(x: 0, y: 0, width: 393, height: 0)
        host.layoutIfNeeded()
        host.frame = CGRect(x: 0, y: 0, width: 393, height: 600)
        host.layoutIfNeeded()
        host.setNeedsLayout()
        host.layoutIfNeeded()

        let fit = TerminalGrid.fit(CGSize(width: 393, height: 600), cell: host.canvas.cell)
        #expect(grids == ["\(fit.cols)x\(fit.rows)"])
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "terminal-\(UUID().uuidString)")! }

    private func pinch(_ host: TerminalHost, _ states: [(UIGestureRecognizer.State, CGFloat)]) {
        let pinch = UIPinchGestureRecognizer()
        host.addGestureRecognizer(pinch)
        for (state, scale) in states {
            pinch.scale = scale
            pinch.state = state
            host.pinched(pinch)
        }
    }

    @Test func aPinchRefitsTheGridOnceAndClearsTheSelection() {
        let host = TerminalHost(defaults: defaults())
        var grids: [String] = []
        host.grid = { grids.append("\($0)x\($1)") }
        host.zoomable = { true }
        host.frame = CGRect(x: 0, y: 0, width: 393, height: 600)
        host.layoutIfNeeded()
        host.canvas.selection = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 2, y: 0))

        pinch(host, [(.began, 1), (.changed, 1.3), (.changed, 1.31)])

        #expect(host.canvas.size == 14)
        #expect(host.canvas.selection == nil)
        let fit = TerminalGrid.fit(CGSize(width: 393, height: 600), cell: host.canvas.cell)
        #expect(grids.count == 2)
        #expect(grids.last == "\(fit.cols)x\(fit.rows)")
    }

    @Test func aPinchWhileThePaneCannotResizeChangesNothing() {
        let host = TerminalHost(defaults: defaults())
        host.zoomable = { false }

        pinch(host, [(.began, 1), (.changed, 1.5)])

        #expect(host.canvas.size == TerminalFontSize.standard)
    }

    @Test func anInterruptedPinchKeepsItsSizeForTheNextPane() {
        let store = defaults()
        let host = TerminalHost(defaults: store)
        host.zoomable = { true }

        pinch(host, [(.began, 1), (.changed, 0.8), (.cancelled, 0.8)])

        #expect(TerminalHost(defaults: store).canvas.size == 9)
    }

    @Test func theKeyboardOffersEveryLayoutTheUserEnabled() {
        #expect(KeyInputView().keyboardType == .default)
    }

    @Test func aLatchedCtrlOffersLatinLettersUntilItIsUsed() {
        let keys = KeyInputView()
        let input = TerminalInput { nil }
        input.ctrlLatched = true
        keys.input = input
        #expect(keys.keyboardType == .asciiCapable)

        input.ctrlLatched = false
        #expect(keys.keyboardType == .default)
        input.ctrlLatched = true
        #expect(keys.keyboardType == .asciiCapable)
        keys.input = nil
        #expect(keys.keyboardType == .default)
    }

    @Test func aTapAsksForTheKeyboardUnlessItClearsASelection() {
        let host = TerminalHost()
        var asked = 0
        host.tapped = { asked += 1 }

        host.canvas.selection = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 2, y: 0))
        host.tap()
        #expect(asked == 0)
        #expect(host.canvas.selection == nil)

        host.tap()
        #expect(asked == 1)
    }

    @Test func copyTakesTheSelectionAsTheMenuOpenedWhenOutputScrollsItAway() {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let host = TerminalHost(pasteboard: pasteboard)
        let terminal = VTerminal(cols: 20, rows: 3)
        terminal.feed(Data("first\r\nsecond\r\nthird".utf8))
        host.canvas.terminal = terminal
        host.canvas.selection = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 4, y: 0))
        _ = host.editMenuInteraction(UIEditMenuInteraction(delegate: host), menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero),
                                     suggestedActions: [])

        terminal.feed(Data("\r\nfourth".utf8))
        host.copySelection()

        #expect(pasteboard.string == "first")
        #expect(host.canvas.selection == nil)
    }
}
