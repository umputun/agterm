import UIKit

/// SelectionHandles puts a handle at each end of the canvas's selection and moves that end by drag, with iOS's magnifier.
@MainActor
final class SelectionHandles: NSObject, UIGestureRecognizerDelegate {
    var grabbed: () -> Void = {}
    var released: () -> Void = {}
    /// area spans both handles in the host.
    private(set) var area = CGRect.null
    private let canvas: TerminalCanvas
    private unowned let host: UIView
    private let start = Handle(dotOnTop: true)
    private let end = Handle(dotOnTop: false)
    // from the middle of the held cell to the finger, so the end does not jump under it
    private var grip = CGVector.zero
    private var loupe: UITextLoupeSession?
    private static let reach: CGFloat = 22

    init(host: UIView, canvas: TerminalCanvas) {
        self.host = host
        self.canvas = canvas
        super.init()
        host.addSubview(start)
        host.addSubview(end)
        // taken at touch-down, before a scroll, a pane swipe, iOS's Back or a new selection can begin with it
        let press = UILongPressGestureRecognizer(target: self, action: #selector(dragged(_:)))
        press.minimumPressDuration = 0
        press.delegate = self
        host.addGestureRecognizer(press)
    }

    /// show places the handles at the ends of `selection`, or hides them for nil, and answers whether that changed anything.
    func show(_ selection: TerminalSelection?) -> Bool {
        let before = area
        area = .null
        if selection == nil { letGo() }
        for (handle, point) in [(start, selection?.first), (end, selection?.last)] {
            guard let point else {
                handle.isHidden = true
                continue
            }
            handle.place(at: caret(beside: point, leading: handle === start))
            handle.isHidden = false
            area = area.union(handle.frame)
        }
        return area != before
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        handle(near: touch.location(in: host)) != nil
    }

    private func handle(near point: CGPoint) -> Handle? {
        [start, end].filter { !$0.isHidden && $0.distance(to: point) <= Self.reach }.min { $0.distance(to: point) < $1.distance(to: point) }
    }

    @objc private func dragged(_ press: UILongPressGestureRecognizer) {
        let finger = press.location(in: host)
        switch press.state {
        case .began:
            guard let selection = canvas.current(), let handle = handle(near: finger) else { return }
            let held = handle === start ? selection.first : selection.last
            let cell = place(of: held)
            grip = CGVector(dx: finger.x - cell.midX, dy: finger.y - cell.midY)
            canvas.select(TerminalSelection(anchor: handle === start ? selection.last : selection.first, end: held))
            loupe = UITextLoupeSession.begin(at: finger, fromSelectionWidgetView: handle, in: host)
            grabbed()
        case .changed:
            // output can end the selection under the finger, which then drags nothing until the lift
            guard var selection = canvas.current() else { return }
            let target = CGPoint(x: finger.x - grip.dx, y: finger.y - grip.dy)
            selection.end = canvas.point(at: host.convert(target, to: canvas))
            if selection != canvas.selection { canvas.select(selection) }
            guard let held = canvas.selection else { return }
            loupe?.move(to: finger, withCaretRect: caret(beside: held.end, leading: held.end < held.anchor), trackingCaret: true)
        default:
            letGo()
            released()
        }
    }

    private func place(of point: TerminalSelection.Point) -> CGRect {
        canvas.convert(canvas.place(of: point), to: host)
    }

    // kept in view where the edge cuts the wide character an end sits on
    private func caret(beside point: TerminalSelection.Point, leading: Bool) -> CGRect {
        let cell = place(of: point), shown = canvas.convert(canvas.bounds, to: host)
        let x = min(max(leading ? cell.minX : cell.maxX, shown.minX), shown.maxX)
        return CGRect(x: x, y: cell.minY, width: Handle.bar, height: cell.height)
    }

    private func letGo() {
        loupe?.invalidate()
        loupe = nil
    }
}

/// Handle is a bar beside a selection's first or last cell, its dot clear of the text.
private final class Handle: UIView {
    static let bar: CGFloat = 2
    private static let dot: CGFloat = 11
    private let dotOnTop: Bool

    init(dotOnTop: Bool) {
        self.dotOnTop = dotOnTop
        super.init(frame: .zero)
        isHidden = true
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func place(at caret: CGRect) {
        frame = CGRect(x: caret.minX - Self.dot / 2, y: caret.minY - (dotOnTop ? Self.dot : 0), width: Self.dot, height: caret.height + Self.dot)
    }

    func distance(to point: CGPoint) -> CGFloat {
        hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), max(frame.minY - point.y, 0, point.y - frame.maxY))
    }

    override func draw(_ rect: CGRect) {
        UIColor.systemBlue.setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: dotOnTop ? 0 : bounds.height - Self.dot, width: Self.dot, height: Self.dot)).fill()
        UIBezierPath(rect: CGRect(x: (Self.dot - Self.bar) / 2, y: dotOnTop ? Self.dot / 2 : 0, width: Self.bar,
                                  height: bounds.height - Self.dot / 2)).fill()
    }
}
