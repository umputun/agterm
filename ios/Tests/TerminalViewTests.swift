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

    @Test func theKeyboardOffersEveryLayoutTheUserEnabled() {
        #expect(KeyInputView().keyboardType == .default)
    }
}
