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

    @Test(arguments: [false, true])
    func aFlickRerouteNearItsLiftSendsNoArrows(movedAfter: Bool) {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var arrows: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { arrows.append($0) })
        let host = TerminalHost()
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        let pan = FixedPan()
        host.addGestureRecognizer(pan)

        pan.state = .began
        host.scrolled(pan)
        screen.feed(Data("\u{1b}[?1049h\u{1b}[?1007h".utf8))
        if movedAfter {
            pan.state = .changed
            host.scrolled(pan)
        }
        pan.state = .ended
        host.scrolled(pan)
        host.tick(0.05)
        #expect(arrows.isEmpty)
    }

    @Test func theKeyboardOffersEveryLayoutTheUserEnabled() {
        #expect(KeyInputView().keyboardType == .default)
    }
}

private final class FixedPan: UIPanGestureRecognizer {
    private var speed: CGFloat = 2000
    override func translation(in view: UIView?) -> CGPoint { .zero }
    override func velocity(in view: UIView?) -> CGPoint { CGPoint(x: 0, y: speed) }
    override func setTranslation(_ translation: CGPoint, in view: UIView?) { speed = 0 }
}
