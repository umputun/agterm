import AppKit
import SwiftUI

extension View {
    // only for the view that takes the click: nested setters flicker
    func pointer(_ cursor: NSCursor) -> some View { modifier(PagePointer(cursor: cursor)) }
}

extension NSView {
    // tracking areas still fire under a covering view
    func isOnTop(at point: NSPoint) -> Bool { window?.contentView?.hitTest(point) === self }

    /// setPointer shows `cursor` for a move over the view, twice for the reason `PagePointer` does.
    func setPointer(_ cursor: NSCursor) {
        cursor.set()
        DispatchQueue.main.async { [weak self] in
            if let self, let window, isOnTop(at: window.mouseLocationOutsideOfEventStream) { cursor.set() }
        }
    }
}

// set at every move and again a turn later: on the way in, the hosting view and the page's text set theirs after the first
private struct PagePointer: ViewModifier {
    let cursor: NSCursor
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                if case .active = phase {
                    hovered = true
                    set()
                    DispatchQueue.main.async { if hovered { set() } }
                } else {
                    leave()
                }
            }
            .onChange(of: isEnabled) { if hovered { set() } }
            .onDisappear { if hovered { leave() } }
    }

    private func set() { (isEnabled ? cursor : .arrow).set() }

    private func leave() {
        hovered = false
        NSCursor.arrow.set()
    }
}
