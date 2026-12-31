import agtermCore
import AppKit

/// ListWidth is the width of the list beside a page's text, one for a Files page's tree and a diff review's files.
@MainActor
final class ListWidth {
    static let shared = ListWidth()
    static let least: CGFloat = 140

    /// stored outlives a view too narrow for it, which draws less.
    var stored: CGFloat = 230 { didSet { if stored != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    var save: ((Double) -> Void)?

    func drawn(in width: CGFloat) -> CGFloat { max(Self.least, min(stored, (width / 2).rounded())) }
}

/// ListRows gives the list beside a page's text the sidebar's font size, in rows tight at any sidebar density. It stays
/// out of the text's theme, whose change draws the text again and drops its selection.
@MainActor
@Observable
final class ListRows {
    static let shared = ListRows()

    var fontSize = CGFloat(AppSettings.defaultSidebarFontSize)

    var small: CGFloat { fontSize - 1 }
    var height: CGFloat { CGFloat(AppSettings.sidebarRowHeight(fontSize: Double(fontSize), density: .compact)) }
}

/// ListDividerHost is a page view with a list at its left edge.
@MainActor
protocol ListDividerHost: NSView {
    /// takesPointer is false while the page is hidden, covered or not loaded.
    var takesPointer: Bool { get }
}

extension NativeTextView: ListDividerHost {}

/// ListDivider is the handle over the line a list draws at its right edge, reaching a little into the text beside it.
@MainActor
final class ListDivider: NSView {
    private static let reach: CGFloat = 4
    private var press: (x: CGFloat, width: CGFloat)?

    /// follow adds `list` and the handle over it right above `sibling`, below whatever floats over the page.
    func follow(_ list: NSView?, in host: NSView, above sibling: NSView?) {
        removeFromSuperview()
        guard let list else { return }
        host.addSubview(list, positioned: .above, relativeTo: sibling)
        host.addSubview(self, positioned: .above, relativeTo: list)
    }

    /// place lays `list` out at the left edge and the handle on its right one; a width of 0 hides both.
    func place(_ list: NSView?, width: CGFloat, height: CGFloat) {
        list?.isHidden = width == 0
        isHidden = width == 0
        list?.frame = NSRect(x: 0, y: 0, width: width, height: height)
        frame = NSRect(x: width - Self.reach - 1, y: 0, width: 2 * Self.reach + 1, height: height)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with _: NSEvent) { paint() }
    override func mouseMoved(with _: NSEvent) { paint() }
    override func mouseExited(with _: NSEvent) { if press == nil, (superview as? any ListDividerHost)?.takesPointer == true { NSCursor.arrow.set() } }

    override func mouseDown(with event: NSEvent) {
        press = (event.locationInWindow.x, frame.minX + Self.reach + 1)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let superview else { return }
        let wanted = max(ListWidth.least, press.width + event.locationInWindow.x - press.x)
        ListWidth.shared.stored = min(wanted, (superview.bounds.width / 2).rounded())
        NSCursor.resizeLeftRight.set()
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = press.map { $0.x != event.locationInWindow.x } ?? false
        press = nil
        if dragged { ListWidth.shared.save?(Double(ListWidth.shared.stored)) }
    }

    // again a turn later, since the views on both sides set their own shape for the same move
    private func paint() {
        guard isUnderPointer else { return }
        NSCursor.resizeLeftRight.set()
        DispatchQueue.main.async { [weak self] in if self?.isUnderPointer == true { NSCursor.resizeLeftRight.set() } }
    }

    // tracking areas still fire under a covering view, and hidden sessions' pages are mounted at the same place
    private var isUnderPointer: Bool {
        guard let window, let host = superview as? any ListDividerHost, host.takesPointer else { return false }
        let point = window.mouseLocationOutsideOfEventStream
        return !isUnderChrome(at: point) && host.hitTest(host.superview?.convert(point, from: nil) ?? point) === self
    }
}
