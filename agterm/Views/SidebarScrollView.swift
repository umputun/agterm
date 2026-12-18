import AppKit

/// SidebarScrollView centers the flagged empty state below the safe area; the empty state is a
/// non-scrolling accessory outside NSScrollView's tiled content.
final class SidebarScrollView: NSScrollView {
    weak var emptyState: NSView?

    override func layout() {
        super.layout()
        guard let emptyState, !emptyState.isHidden else { return }
        let size = emptyState.fittingSize
        let width = min(size.width, max(0, bounds.width - 32))
        let top = safeAreaInsets.top + 40
        let y = isFlipped ? top : bounds.height - top - size.height
        emptyState.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: y.rounded(), width: width, height: size.height)
    }
}
