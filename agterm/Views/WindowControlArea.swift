import AppKit
import SwiftUI

/// A SwiftUI layer behind the custom titlebar's decorative regions (the title text and the empty
/// spacers, which opt out of SwiftUI hit-testing) so the header behaves like a real title bar: a
/// single-click drag moves the window (`performDrag`), a double-click runs the user's configured
/// title-bar action. The custom titlebar is SwiftUI, not AppKit's native title bar, so the OS
/// double-click handling never reaches it; the interactive header buttons render in front and keep their
/// own clicks. It wraps an AppKit view whose `mouseDown` must see every click to tell a double-click from
/// a drag, so nothing else may start a move first: `mouseDownCanMoveWindow` is off, and a hit-testable
/// shape keeps the header out of the window server's title-bar drag region, where that flag is ignored.
struct WindowControlArea: View {
    var body: some View {
        ControlLayer()
            // SwiftUI leaves non-hit-testable content in the title-bar drag region and ignores
            // `mouseDownCanMoveWindow` here, so without this shape the window server drags the window from the
            // header itself, before our `mouseDown`. AppKit then never registers the start once `performDrag`
            // follows, and every step re-fits the frame: the window jumps off the pointer at a display edge.
            .background { Color.clear.contentShape(Rectangle()) }
    }

    private struct ControlLayer: NSViewRepresentable {
        func makeNSView(context _: Context) -> TitlebarControlView { TitlebarControlView() }
        func updateNSView(_: TitlebarControlView, context _: Context) {}
    }

    final class TitlebarControlView: NSView {
        private struct Press {
            let pointer: NSPoint
            let origin: NSPoint
            var following = false
        }

        private static let dragSlop: CGFloat = 3
        private var press: Press?

        override var mouseDownCanMoveWindow: Bool { false }

        // otherwise AppKit can use the first press just to raise an inactive window
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { event?.type == .leftMouseDown }

        override func mouseDown(with event: NSEvent) {
            press = nil
            if event.clickCount == 2 {
                performTitlebarDoubleClickAction()
                return
            }
            guard let window else { return }
            press = Press(pointer: window.convertPoint(toScreen: event.locationInWindow), origin: window.frame.origin)
            // a single click that turns into a drag moves the window; a plain click returns at once.
            window.performDrag(with: event)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willMoveNotification, object: nil)
            guard let newWindow else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(systemDragStarted),
                                                   name: NSWindow.willMoveNotification, object: newWindow)
        }

        /// macOS can refuse `performDrag` without telling the app (FB25207761). Accepted and refused drags both
        /// deliver `mouseDragged`, so only `willMove` says AppKit is moving the window and this view must not.
        @objc private func systemDragStarted(_: Notification) {
            press = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let press, !window.styleMask.contains(.fullScreen) else { return }
            // the event's own position: the live one can already be past the release when the main thread is behind
            let pointer = event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation
            let dx = pointer.x - press.pointer.x, dy = pointer.y - press.pointer.y
            guard press.following || hypot(dx, dy) > Self.dragSlop else { return }
            self.press?.following = true
            var origin = NSPoint(x: press.origin.x + dx, y: press.origin.y + dy)
            // the display under the pointer, not `window.screen`, which would hold the window below a display above
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) {
                origin.y = min(origin.y, screen.visibleFrame.maxY - window.frame.height)
            }
            window.setFrameOrigin(origin)
        }

        override func mouseUp(with _: NSEvent) {
            press = nil
        }

        /// Mirror AppKit's native title-bar double-click by honoring Desktop & Dock ▸ "Double-click a
        /// window's title bar to" (`AppleActionOnDoubleClick` in `NSGlobalDomain`): Zoom/Fill → zoom,
        /// Minimize → miniaturize, "Do Nothing" → no-op. The key is absent until the user changes it from
        /// the macOS default (Zoom), so an untouched system reads `nil` here and still zooms. Read live on
        /// each double-click, so a setting change needs no relaunch. "Fill" maps to `zoom`, the closest
        /// standard NSWindow action (true Fill uses the newer window-tiling APIs); zoom matches the
        /// `window.zoom` control command, while the plain green button does native full screen.
        private func performTitlebarDoubleClickAction() {
            guard let window else { return }
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize":
                window.performMiniaturize(nil)
            case "None":
                break
            default: // "Maximize", "Fill", or unset (macOS default) → zoom
                window.zoom(nil)
            }
        }
    }
}
