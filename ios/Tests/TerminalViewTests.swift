import Foundation
import Testing
import UIKit.UIGestureRecognizerSubclass
@testable import agterm

@MainActor
struct TerminalViewTests {
    private func pinch(_ host: TerminalHost, _ states: [(UIGestureRecognizer.State, CGFloat)]) {
        let pinch = UIPinchGestureRecognizer()
        host.addGestureRecognizer(pinch)
        for (state, scale) in states {
            pinch.scale = scale
            pinch.state = state
            host.pinched(pinch)
        }
    }

    @Test(arguments: ["typing", "touch", "cover", "ctrl", "route"])
    func anyInputOrACoverEndsAGlideOnTheArrowRouteWithNoArrowAfterIt(brake: String) {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var arrows: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { arrows.append($0) })
        screen.feed(Data("\u{1b}[?1049h\u{1b}[?1007h".utf8))
        let host = TerminalHost()
        host.attach(screen)
        host.canvas.terminal = screen.terminal

        host.glide(velocity: 2000, at: TerminalSelection.Point(x: 0, y: 0))
        host.tick(0.05)
        let sent = arrows.count
        #expect(sent > 0)

        switch brake {
        case "typing": screen.input.key(.enter)
        case "touch": host.touchesBegan([], with: nil)
        case "ctrl": screen.input.ctrlLatched = true
        case "route": screen.feed(Data("\u{1b}[?1000h".utf8))
        default: host.covered = true
        }
        host.tick(0.05)
        #expect(arrows.count == sent)
    }

    @Test func theKeyboardOffersEveryLayoutTheUserEnabled() {
        #expect(KeyInputView().keyboardType == .default)
    }
}
