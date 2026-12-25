import SwiftUI
import UIKit

/// TerminalView shows a pane's terminal with local scroll and selection, and holds the keyboard while `keyboard` is set.
/// A tap on it calls `showKeyboard`. `grid` reports what fits above the keyboard and key row, even when `fixed` keeps the host's grid.
struct TerminalView: View {
    let screen: TerminalScreen
    let keyboard: Bool
    /// covered is whether a card, page, sheet or compose is over the terminal, which allows no scroll glide, no selection and no keys.
    var covered = false
    var hidesCursor = false
    /// bottomCover is how far up from its bottom an editor over the terminal hides it; the cursor row stays above it.
    var bottomCover: CGFloat = 0
    var showKeyboard: () -> Void = {}
    /// openLink gets the link picked with Open Link in a selection's menu.
    var openLink: (URL) -> Void = { _ in }
    /// switchPane moves to the split pane `step` segments away after a sideways swipe; nil when there is no split.
    var switchPane: ((_ step: Int) -> Void)?
    /// zoomable answers, at each pinch step, whether the pane may take a new size now.
    var zoomable: () -> Bool = { false }
    /// fixed is a pty size kept from the host, which the view pans and zooms over instead of fitting.
    var fixed: KeptGrid?
    let grid: (_ cols: Int, _ rows: Int) -> Void

    var body: some View {
        TerminalHostView(screen: screen, open: screen.open, keyboard: keyboard, covered: covered, hidesCursor: hidesCursor, bottomCover: bottomCover,
                         showKeyboard: showKeyboard, openLink: openLink, switchPane: switchPane, zoomable: zoomable, fixed: fixed, grid: grid)
            .ignoresSafeArea(.keyboard)
    }
}

private struct TerminalHostView: UIViewRepresentable {
    let screen: TerminalScreen
    let open: Bool
    let keyboard: Bool
    let covered: Bool
    let hidesCursor: Bool
    let bottomCover: CGFloat
    let showKeyboard: () -> Void
    let openLink: (URL) -> Void
    let switchPane: ((Int) -> Void)?
    let zoomable: () -> Bool
    let fixed: KeptGrid?
    let grid: (_ cols: Int, _ rows: Int) -> Void

    func makeUIView(context: Context) -> TerminalHost {
        TerminalHost()
    }

    func updateUIView(_ host: TerminalHost, context: Context) {
        host.attach(screen)
        host.grid = grid
        host.tapped = showKeyboard
        host.openLink = openLink
        host.switchPane = switchPane
        host.zoomable = zoomable
        if host.canvas.terminal !== screen.terminal { host.stopGlide() }
        host.canvas.terminal = screen.terminal
        host.inputOpen = open
        host.covered = covered
        host.canvas.hidesCursor = hidesCursor
        host.bottomCover = bottomCover
        host.fixed = fixed
        DispatchQueue.main.async {
            guard keyboard != host.keys.isFirstResponder else { return }
            host.stopGlide()
            if keyboard { host.keys.becomeFirstResponder() } else { host.keys.resignFirstResponder() }
        }
    }
}

/// TerminalHost lays out the canvas, scrolls it by drag, selects words by long press with Copy and a link's actions, asks for the keyboard on a tap,
/// changes the font size by pinch, and tracks the keyboard so the canvas knows how much of it stays visible.
@MainActor
final class TerminalHost: UIView, @preconcurrency UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
    static let margin: CGFloat = 8
    let canvas: TerminalCanvas
    let keys = KeyInputView()
    // clips the moving drawing at the last row, so the slack the grid leaves below it never shows a row it cannot select
    private let viewport = UIView()
    private var bottom = CGFloat.infinity
    var grid: (Int, Int) -> Void = { _, _ in }
    /// tapped runs on a tap that has no selection to clear.
    var tapped: () -> Void = {}
    var openLink: (URL) -> Void = { _ in }
    var switchPane: ((Int) -> Void)?
    var zoomable: () -> Bool = { false }
    private let defaults: UserDefaults
    private let pasteboard: UIPasteboard
    private var pinchStart: CGFloat?
    private weak var screen: TerminalScreen?
    private var fitted: (cols: Int, rows: Int)?
    /// inputOpen follows the pane's input; a change ends a glide, and the cursor blinks only while it is open.
    var inputOpen = false {
        didSet {
            canvas.blinks = inputOpen
            if inputOpen != oldValue { stopGlide() }
        }
    }
    var bottomCover: CGFloat = 0 {
        didSet {
            guard bottomCover != oldValue else { return }
            if bottomCover > 0 { canvas.follows = true }
            uncover()
        }
    }
    private var keyboardFrame: CGRect?
    var covered = false {
        didSet {
            guard covered != oldValue else { return }
            if covered {
                stopGlide()
                // a drag begun before the cover would go on scrolling the program through it
                pan.isEnabled = false
                pan.isEnabled = true
                deselect()
            }
            // the keyboard moves to a cover's own editor a runloop later, and a key held through that reaches the pane
            keys.input = covered ? nil : screen?.input
        }
    }
    var fixed: KeptGrid? {
        didSet { if fixed != oldValue { fixedChanged() } }
    }
    // the fixed grid's first fit waits for a laid-out size
    private var needsFit = false
    /// leastZoom is the size that fits the fixed grid in the laid-out view, the floor a pinch zooms out to.
    private var leastZoom = TerminalFontSize.range.lowerBound
    private var dragged: CGFloat = 0
    private var dragRoute: ScrollRoute?
    private var sideways = false
    // a drag begun over a selection stays idle to its end: output can end the selection before the finger lifts
    private var held = false
    // a split switch takes a clearly sideways start, so a diagonal scroll or pan never turns into one
    private var turns = false
    // how far a sideways drag in a split went past the grid's edge, negative to the left
    private var pull: CGFloat = 0
    // a touch that stopped a glide does not also count as a tap, as in a scroll view
    private var braked = false
    private var glide: ScrollMomentum?
    private weak var glideTerminal: VTerminal?
    private var glideLink: CADisplayLink?
    private var lastTick: CFTimeInterval?
    // the word the press began on, and the selection it last set, which tells how far rows moved since
    private var pressed: (word: TerminalSelection, selection: TerminalSelection)?
    private lazy var handles = SelectionHandles(host: self, canvas: canvas)
    private lazy var menu = UIEditMenuInteraction(delegate: self)
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))

    init(defaults: UserDefaults = .standard, pasteboard: UIPasteboard = .general) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        canvas = TerminalCanvas(size: TerminalFontSize.stored(in: defaults))
        super.init(frame: .zero)
        backgroundColor = .clear
        viewport.clipsToBounds = true
        viewport.addSubview(canvas)
        addSubview(viewport)
        addSubview(keys)
        canvas.framed = { [weak self] background, bottom in
            self?.layer.backgroundColor = background
            self?.bottom = bottom
            self?.clip()
            self?.showSelection()
            if self?.slides == false { self?.show(0) }
        }
        keys.latchChanged = { [weak self] in self?.stopGlide() }
        addInteraction(menu)
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)
        let move = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        move.minimumNumberOfTouches = 2
        move.delegate = self
        addGestureRecognizer(move)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(selected(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        handles.grabbed = { [weak self] in self?.menu.dismissMenu() }
        handles.released = { [weak self] in self?.showMenu() }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: UIResponder.keyboardWillChangeFrameNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stopGlide), name: UIApplication.willResignActiveNotification, object: nil)
        accessibilityIdentifier = "pane-terminal"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func attach(_ screen: TerminalScreen) {
        guard self.screen !== screen else { return }
        stopGlide()
        self.screen = screen
        keys.input = covered ? nil : screen.input
        canvas.held = { [weak screen] in screen?.held }
        screen.redraw = { [weak self] in self?.canvas.setNeedsDisplay() }
        screen.onInput = { [weak self] in
            self?.stopGlide()
            self?.canvas.follows = true
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopGlide() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // a selection or a scroll acts on the terminal's own cells, so they have to be the ones on screen
        screen?.release()
        braked = glide != nil
        // a settle with no glide behind it runs on, so a drag can take the text from where it is drawn
        if braked {
            let shown = canvas.transform.ty
            stopGlide()
            if slides { settle(shown) }
        }
        super.touchesBegan(touches, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let fixed, bounds.width > 0, bounds.height > 0 {
            leastZoom = TerminalGrid.fitSize(cols: fixed.grid.cols, rows: fixed.grid.rows, in: area.size,
                                             range: 2...TerminalFontSize.range.upperBound, cell: TerminalCanvas.cell(size:))
            let size = needsFit ? leastZoom : min(max(canvas.size, leastZoom), TerminalFontSize.range.upperBound)
            // a glide measured its stop in rows of the old size
            if size != canvas.size { stopGlide() }
            canvas.size = size
            needsFit = false
        }
        canvas.place(in: area.size)
        uncover()
        clip()
        // the phone-size fallback is the stored text size's fit, never the view's zoom
        let fit = TerminalGrid.fit(area.size, cell: fixed == nil ? canvas.cell : TerminalCanvas.cell(size: TerminalFontSize.stored(in: defaults)))
        guard bounds.width > 0, bounds.height > 0, fitted.map({ $0 != fit }) ?? true else { return }
        fitted = fit
        grid(fit.cols, fit.rows)
    }

    /// area is where the rows go: the view less what the window's safe area does not already leave of the side margins.
    private var area: CGRect {
        let safe = window?.safeAreaInsets ?? .zero
        return bounds.inset(by: UIEdgeInsets(top: 0, left: max(0, Self.margin - safe.left), bottom: 0, right: max(0, Self.margin - safe.right)))
    }

    private func clip() {
        let frame = CGRect(x: area.minX, y: 0, width: area.width, height: min(bounds.height, bottom))
        if viewport.frame != frame { viewport.frame = frame }
    }

    @objc private func keyboardMoved(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        // a hidden keyboard's frame lies off screen, and kept it would read as a cover after a rotation
        keyboardFrame = window?.screen.bounds.intersects(end) == true ? end : nil
        if keyboardCover > 0 { canvas.follows = true }
        uncover()
    }

    // measured against the current bounds, since the host can resize after the keyboard notification; the frame is in
    // the screen's coordinates, not the window's
    private var keyboardCover: CGFloat {
        guard let keyboardFrame, let screen = window?.screen else { return 0 }
        return bounds.intersection(convert(keyboardFrame, from: screen.coordinateSpace)).height
    }

    private func uncover() {
        let hidden = max(keyboardCover, bottomCover)
        canvas.visibleHeight = hidden > 0 ? bounds.height - hidden : nil
    }

    private func fixedChanged() {
        stopGlide()
        deselect()
        canvas.pans = fixed != nil
        canvas.follows = false
        canvas.origin = .zero
        needsFit = fixed != nil
        if fixed == nil { canvas.size = TerminalFontSize.stored(in: defaults) }
        setNeedsLayout()
    }

    @objc private func moved(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began { held = canvas.selection != nil }
        guard canvas.pans, !covered, !held else { return }
        let step = pan.translation(in: self)
        pan.setTranslation(.zero, in: self)
        move(by: step)
    }

    private func move(by step: CGPoint) {
        canvas.follows = false
        canvas.origin = CGPoint(x: canvas.origin.x - step.x, y: canvas.origin.y - step.y)
        canvas.setNeedsDisplay()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // only pinch and the two-finger pan have this delegate, so they run together and nothing else does
        other.delegate === self
    }

    @objc func scrolled(_ pan: UIPanGestureRecognizer) {
        // decided ahead of the guard, so a drag the guard turns away at .began carries no earlier drag's axis
        if pan.state == .began {
            // a pan begins with zero translation, so only its velocity shows which way it set off
            let start = pan.velocity(in: self)
            let wide = CGFloat(canvas.terminal?.cols ?? 0) * canvas.cell.width > area.width
            held = canvas.selection != nil
            let free = !held && !covered
            turns = free && switchPane != nil && PaneSwipe.starts(start)
            sideways = turns || free && canvas.pans && wide && abs(start.x) > abs(start.y)
        }
        guard !held, canvas.terminal != nil else { return }
        let dropped = pan.state == .cancelled || pan.state == .failed
        if dropped || !slides { show(0) }
        if dropped {
            letGo()
            return
        }
        // locked until lift: a sideways drag's own y motion or release speed would scroll rows or send the program keys
        if sideways {
            let step = pan.translation(in: self).x
            // resetting the translation also resets the velocity
            let flick = pan.velocity(in: self).x
            pan.setTranslation(.zero, in: self)
            sidestep(step)
            if pan.state == .ended { turn(flick: flick) }
            return
        }
        let route = screen?.input.scrollRoute
        // following the cursor would move a kept grid back over every row this drag scrolls
        if route == .local { canvas.follows = false }
        if pan.state == .began {
            dragged = slides ? -(canvas.layer.presentation()?.affineTransform().ty ?? 0) : 0
            dragRoute = route
        }
        // distance and speed gathered on one route would reach another: a slice as a whole row, a flick as arrow keys
        if route != dragRoute {
            dragRoute = route
            pan.setTranslation(.zero, in: self)
            dragged = 0
            if pan.state == .ended { return show(0) }
        }
        let cell = canvas.point(at: pan.location(in: canvas))
        let rows = Int((pan.translation(in: self).y - dragged) / canvas.cell.height)
        dragged += CGFloat(rows) * canvas.cell.height
        if rows != 0 { scroll(rows, at: cell) }
        let rest = pan.translation(in: self).y - dragged
        let shown = slide(rest)
        dragged += rest - (shown ?? rest)
        guard pan.state == .ended else { return }
        glide(velocity: pan.velocity(in: self).y, at: cell, carry: shown ?? 0)
        if glide == nil { settle(shown ?? 0) }
    }

    private func sidestep(_ dx: CGFloat) {
        let edge = canvas.pans ? max(0, CGFloat(canvas.terminal?.cols ?? 0) * canvas.cell.width - area.width) : 0
        let proposed = canvas.origin.x - pull - dx
        let x = min(max(proposed, 0), edge)
        // a drag held at the edge still stops the view following the cursor away from under the finger
        if canvas.pans { canvas.follows = false }
        if x != canvas.origin.x { move(by: CGPoint(x: canvas.origin.x - x, y: 0)) }
        pull = turns ? x - proposed : 0
        viewport.bounds.origin.x = -pull / 2
    }

    private func turn(flick: CGFloat) {
        let pulled = letGo()
        guard let step = PaneSwipe.step(pulled: pulled, flick: flick, width: bounds.width) else { return }
        switchPane?(step)
    }

    @discardableResult
    private func letGo() -> CGFloat {
        let pulled = pull
        pull = 0
        if pulled != 0 {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.viewport.bounds.origin.x = 0 }
        }
        return pulled
    }

    /// slide moves the drawing by `rest`, the part of a row a local drag has not scrolled yet, and answers how much of it
    /// shows: 0 toward an edge with no row beyond it, nil when the drag scrolls whole rows only.
    private func slide(_ rest: CGFloat) -> CGFloat? {
        guard slides, let terminal = canvas.terminal else {
            show(0)
            return nil
        }
        let history = terminal.history
        let shown = rest > 0 && history.above || rest < 0 && history.below ? rest : 0
        show(shown)
        return shown
    }

    // a program's route takes whole rows, and so does the shift that keeps the cursor above the keyboard
    private var slides: Bool {
        SmoothScroll.on(in: defaults) && !covered && canvas.shift == 0 && screen?.input.scrollRoute == .local
    }

    private func show(_ offset: CGFloat) {
        canvas.layer.removeAllAnimations()
        canvas.transform = CGAffineTransform(translationX: 0, y: offset)
    }

    /// settle ends a slide on the nearest whole row: the row is scrolled at once and only the drawing eases into place.
    private func settle(_ offset: CGFloat) {
        guard offset != 0 else { return }
        let row: CGFloat = abs(offset) * 2 >= canvas.cell.height ? (offset > 0 ? 1 : -1) : 0
        if row != 0 {
            screen?.release()
            canvas.terminal?.scroll(-Int(row))
            canvas.setNeedsDisplay()
        }
        show(offset - row * canvas.cell.height)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.canvas.transform = .identity }
    }

    private func scroll(_ rows: Int, at cell: TerminalSelection.Point) {
        // the pane can resize under a drag already on, whose touch down came before the hold
        screen?.release()
        if screen?.input.scroll(-rows, at: cell) == true { return }
        canvas.terminal?.scroll(-rows)
        canvas.setNeedsDisplay()
    }

    /// glide keeps a released drag moving at `velocity` points per second, slowing as a scroll view does.
    func glide(velocity: CGFloat, at cell: TerminalSelection.Point, carry: CGFloat = 0) {
        stopGlide()
        guard !covered, let screen, let momentum = ScrollMomentum(velocity: velocity, rowHeight: canvas.cell.height, route: screen.input.scrollRoute,
                                                        cell: cell, carry: carry, lands: slides) else { return }
        glide = momentum
        show(carry)
        glideTerminal = canvas.terminal
        guard window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(ticked(_:)))
        link.add(to: .main, forMode: .common)
        glideLink = link
    }

    @objc private func ticked(_ link: CADisplayLink) {
        let seconds = link.targetTimestamp - (lastTick ?? link.timestamp)
        lastTick = link.targetTimestamp
        tick(seconds)
    }

    /// tick moves the glide `seconds` on. A glide keeps the route it had at lift: on another one its arrow keys could
    /// step shell history.
    func tick(_ seconds: TimeInterval) {
        guard var momentum = glide, let screen, canvas.selection == nil, canvas.terminal === glideTerminal,
              screen.input.scrollRoute == momentum.route else {
            return stopGlide()
        }
        guard let rows = momentum.advance(seconds, rowHeight: canvas.cell.height) else {
            let shown = canvas.transform.ty
            stopGlide()
            return settle(shown)
        }
        if rows != 0 { scroll(rows, at: momentum.cell) }
        let shown = slide(momentum.carry)
        // a glide pinned at a history edge moves nothing and would hold the next tap for seconds
        if momentum.lands, shown == 0, momentum.carry != 0 { return stopGlide() }
        if shown == nil, momentum.route == .local, let history = canvas.terminal?.history,
           !(momentum.older ? history.above : history.below) {
            return stopGlide()
        }
        if let shown { momentum.carry = shown } else { momentum.stopLanding() }
        glide = momentum
    }

    @objc func stopGlide() {
        // a drag still under the finger goes on from here, so the slice it moved is not scrolled again on its next move
        dragged = pan.translation(in: self).y
        show(0)
        glide = nil
        glideLink?.invalidate()
        glideLink = nil
        lastTick = nil
    }

    @objc func pinched(_ pinch: UIPinchGestureRecognizer) {
        if fixed != nil { return zoomView(pinch) }
        switch pinch.state {
        case .began:
            pinchStart = canvas.selection == nil ? canvas.size : nil
        case .changed:
            guard let start = pinchStart, zoomable() else { return }
            zoom(to: TerminalFontSize.clamped(start * pinch.scale))
        case .ended, .cancelled, .failed:
            // the grid already follows every applied size, so an interrupted pinch keeps it too
            if pinchStart != nil { TerminalFontSize.store(canvas.size, in: defaults) }
            pinchStart = nil
        default:
            break
        }
    }

    /// zoomView scales a kept host grid around the fingers; the zoom is the view's own and never stored.
    private func zoomView(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            pinchStart = canvas.selection == nil ? canvas.size : nil
        case .changed:
            guard let start = pinchStart, !covered else { return }
            let size = (min(max(start * pinch.scale, leastZoom), TerminalFontSize.range.upperBound) * 4).rounded() / 4
            guard size != canvas.size else { return }
            let focus = pinch.location(in: viewport)
            let before = canvas.cell
            let cells = CGPoint(x: (focus.x + canvas.origin.x) / before.width, y: (focus.y + canvas.origin.y) / before.height)
            canvas.size = size
            canvas.origin = CGPoint(x: cells.x * canvas.cell.width - focus.x, y: cells.y * canvas.cell.height - focus.y)
            canvas.follows = false
            // the canvas's margins are a row of the new size
            canvas.place(in: area.size)
        default:
            pinchStart = nil
        }
    }

    // the refit runs now, while the pane still lets the phone resize it, not in a later layout pass
    func zoom(to size: CGFloat) {
        guard size != canvas.size else { return }
        deselect()
        canvas.size = size
        setNeedsLayout()
        layoutIfNeeded()
    }

    @objc private func selected(_ press: UILongPressGestureRecognizer) {
        screen?.release()
        guard let terminal = canvas.terminal else { return }
        switch press.state {
        case .began:
            // a card can come up while the finger waits out the hold
            guard !covered else { return }
            let word = word(at: press.location(in: canvas), in: terminal)
            pressed = (word, word)
            canvas.select(word)
        case .changed:
            guard let pressed, let shown = canvas.current() else { return }
            let word = pressed.word.moved(rows: shown.first.y - pressed.selection.first.y)
            let selection = word.joined(with: self.word(at: press.location(in: canvas), in: terminal))
            if selection != shown { canvas.select(selection) }
            self.pressed = (word, selection)
        default:
            pressed = nil
            showSelection()
            if press.state == .ended { showMenu() }
        }
    }

    private func word(at location: CGPoint, in terminal: VTerminal) -> TerminalSelection {
        let point = canvas.point(at: location)
        let whole = TerminalLink.selection(at: point, of: terminal) ?? terminal.word(at: point)
        return whole.flatMap(canvas.clipped) ?? TerminalSelection(anchor: point, end: point)
    }

    private func showMenu() {
        guard canvas.selection != nil else { return }
        menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: handles.area.midX, y: handles.area.minY)))
    }

    private func showSelection() {
        let selection = pressed == nil ? canvas.selection : nil
        let moved = handles.show(selection)
        guard moved else { return }
        if selection == nil { menu.dismissMenu() } else { menu.updateVisibleMenuPosition(animated: false) }
    }

    private func deselect() {
        canvas.select(nil)
        showSelection()
    }

    @objc func tap() {
        guard !braked else { return }
        guard canvas.selection == nil else { return deselect() }
        tapped()
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let selection = canvas.current(), let terminal = canvas.terminal else { return nil }
        let copy = UIAction(title: "Copy") { [weak self] _ in self?.copySelection() }
        guard let link = TerminalLink.url(in: selection, of: terminal) else { return UIMenu(children: [copy]) }
        return UIMenu(children: [
            copy,
            UIAction(title: "Open Link") { [weak self] _ in
                self?.deselect()
                self?.openLink(link)
            },
            UIAction(title: "Copy Link") { [weak self] _ in
                self?.pasteboard.string = link.absoluteString
                self?.deselect()
            },
        ])
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        handles.area
    }

    func copySelection() {
        guard canvas.selection != nil else { return }
        pasteboard.string = canvas.selectedText
        deselect()
    }
}

/// PaneSwipe judges a one-finger sideways drag between the panes of a split, the same over the terminal and over a page.
enum PaneSwipe {
    static func starts(_ velocity: CGPoint) -> Bool { abs(velocity.x) > 2 * abs(velocity.y) }

    /// step is the pane a drag let go at `pulled` turns to: 1 for the next, -1 for the one before, nil for neither.
    static func step(pulled: CGFloat, flick: CGFloat, width: CGFloat) -> Int? {
        guard abs(pulled) * 2 >= width || abs(pulled) >= 60 && flick * pulled > 0 && abs(flick) >= 800 else { return nil }
        return pulled < 0 ? 1 : -1
    }
}

/// KeptGrid is a host's pty size the view keeps for one pane, so another pane of the split starts its own view.
struct KeptGrid: Equatable {
    let grid: PtyGrid
    let pane: UUID
}

/// ScrollMomentum is the glide after a drag: the release velocity decaying as a scroll view's does, handed out as whole
/// rows. carry is the distance moved but not yet handed out. A glide that lands comes to rest on a whole row of its own.
struct ScrollMomentum {
    let route: ScrollRoute
    let cell: TerminalSelection.Point
    var carry: CGFloat
    private var velocity: CGFloat
    // the log of the per millisecond velocity factor
    private var decay = log(Self.rate)
    // the distance left to the row a landing glide rests on
    private var rest: CGFloat?
    private static let rate = UIScrollView.DecelerationRate.normal.rawValue
    // rows per second below which a glide that does not land ends rather than crawl a row at a time
    private static let stopSpeed: CGFloat = 3

    init?(velocity: CGFloat, rowHeight: CGFloat, route: ScrollRoute, cell: TerminalSelection.Point, carry: CGFloat = 0,
          lands: Bool = false) {
        guard abs(velocity) >= Self.stopSpeed * rowHeight else { return nil }
        self.velocity = velocity
        self.carry = carry
        self.route = route
        self.cell = cell
        guard lands else { return }
        // the row nearest where a scroll view would stop: rounding shifts it by at most half a row, less than the
        // shortest coast, so the glide never turns back
        let coast = velocity / (-1000 * decay)
        let rest = ((carry + coast) / rowHeight).rounded() * rowHeight - carry
        self.rest = rest
        decay = -velocity / (1000 * rest)
    }

    var lands: Bool { rest != nil }
    /// older is a glide toward the start of history.
    var older: Bool { velocity > 0 }

    /// stopLanding leaves the glide to end below the stop speed at a scroll view's rate.
    mutating func stopLanding() {
        guard rest != nil else { return }
        rest = nil
        decay = log(Self.rate)
    }

    /// advance moves `seconds` along and returns the rows passed, nil once the glide has stopped. The distance is the
    /// integral of `velocity * e^(decay * ms)`.
    mutating func advance(_ seconds: TimeInterval, rowHeight: CGFloat) -> Int? {
        guard rest.map({ $0 != 0 }) ?? (abs(velocity) >= Self.stopSpeed * rowHeight) else { return nil }
        let factor = exp(decay * CGFloat(seconds * 1000))
        var step = velocity * (factor - 1) / (1000 * decay)
        velocity *= factor
        if let left = rest {
            // cap the exponential tail so it stops consuming taps
            if abs(left - step) < 0.5 { step = left }
            rest = left - step
        }
        carry += step
        guard rest != 0 else {
            defer { carry = 0 }
            return Int((carry / rowHeight).rounded())
        }
        let rows = Int(carry / rowHeight)
        carry -= CGFloat(rows) * rowHeight
        return rows
    }
}

/// KeyInputView takes the keyboard and hands every key to the input as its own write.
@MainActor
final class KeyInputView: UIView, UITextInput {
    var input: TerminalInput? {
        didSet {
            oldValue?.latchChanged = {}
            input?.latchChanged = { [weak self] in
                self?.offerLetters()
                self?.latchChanged()
            }
            offerLetters()
        }
    }
    var latchChanged: () -> Void = {}
    var hasText: Bool { true }
    override var canBecomeFirstResponder: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

    // a hardware Escape never arrives as a press while a text input is first responder
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escaped))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func escaped() { input?.key(.escape) }

    // ctrl reaches only ASCII keys, so a latched ctrl swaps in a Latin layout for its one key
    private func offerLetters() {
        let type: UIKeyboardType = input?.ctrlLatched == true ? .asciiCapable : .default
        guard keyboardType != type else { return }
        keyboardType = type
        if isFirstResponder { reloadInputViews() }
    }

    func insertText(_ text: String) { input?.insert(text) }

    func deleteBackward() { input?.key(.backspace) }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = presses
        for press in presses {
            guard let pressed = press.key, let key = Self.key(pressed) else { continue }
            rest.remove(press)
            input?.key(key)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    private static func key(_ key: UIKey) -> PaneKey? {
        switch key.keyCode {
        case .keyboardUpArrow: return .up
        case .keyboardDownArrow: return .down
        case .keyboardRightArrow: return .right
        case .keyboardLeftArrow: return .left
        case .keyboardTab: return key.modifierFlags.contains(.shift) ? .shiftTab : .tab
        default: break
        }
        guard key.modifierFlags.contains(.control), let letter = key.charactersIgnoringModifiers.lowercased().first,
              letter >= "a", letter <= "z" else { return nil }
        return .ctrl(letter)
    }
}

// the keyboard repeats a held Backspace only for a text input, so the view poses as one holding a single placeholder
// character, caret after it; nothing is composed or selected there
extension KeyInputView {
    var selectedTextRange: UITextRange? {
        get { PlaceholderRange(1, 1) }
        set {} // swiftlint:disable:this unused_setter_value
    }
    var markedTextRange: UITextRange? { nil }
    var markedTextStyle: [NSAttributedString.Key: Any]? {
        get { nil }
        set {} // swiftlint:disable:this unused_setter_value
    }
    var beginningOfDocument: UITextPosition { PlaceholderPosition(0) }
    var endOfDocument: UITextPosition { PlaceholderPosition(1) }

    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
    func unmarkText() {}
    // the placeholder stands for nothing in the pane, so a replaced range deletes nothing there
    func replace(_ range: UITextRange, withText text: String) {
        guard !text.isEmpty else { return }
        insertText(text)
    }
    func text(in range: UITextRange) -> String? { range.isEmpty ? "" : " " }

    func textRange(from fromPosition: UITextPosition, to toPosition: UITextPosition) -> UITextRange? {
        guard let from = fromPosition as? PlaceholderPosition, let to = toPosition as? PlaceholderPosition else { return nil }
        return PlaceholderRange(min(from.offset, to.offset), max(from.offset, to.offset))
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let position = position as? PlaceholderPosition, (0...1).contains(position.offset + offset) else { return nil }
        return PlaceholderPosition(position.offset + offset)
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        self.position(from: position, offset: direction == .left || direction == .up ? -offset : offset)
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let lhs = (position as? PlaceholderPosition)?.offset ?? 0, rhs = (other as? PlaceholderPosition)?.offset ?? 0
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    func offset(from: UITextPosition, to toPosition: UITextPosition) -> Int {
        ((toPosition as? PlaceholderPosition)?.offset ?? 0) - ((from as? PlaceholderPosition)?.offset ?? 0)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        PlaceholderRange(0, 1)
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection {
        .leftToRight
    }

    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}
    func firstRect(for range: UITextRange) -> CGRect { .zero }
    func caretRect(for position: UITextPosition) -> CGRect { .zero }
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] { [] }
    func closestPosition(to point: CGPoint) -> UITextPosition? { endOfDocument }
    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? { range.end }
    func characterRange(at point: CGPoint) -> UITextRange? { nil }
}

private final class PlaceholderPosition: UITextPosition {
    let offset: Int
    init(_ offset: Int) { self.offset = offset }
}

private final class PlaceholderRange: UITextRange {
    private let lo: PlaceholderPosition
    private let hi: PlaceholderPosition
    init(_ lo: Int, _ hi: Int) {
        self.lo = PlaceholderPosition(lo)
        self.hi = PlaceholderPosition(hi)
    }
    override var start: UITextPosition { lo }
    override var end: UITextPosition { hi }
    override var isEmpty: Bool { lo.offset == hi.offset }
}

/// KeyRow is two rows of the keys the software keyboard lacks, every key one tap: esc, tab, ^C, ctrl, shift-tab, paste
/// and compose over the keyboard toggle, the arrows and a two-cell return. A held arrow repeats (`KeyRepeat`).
struct KeyRow: View {
    let screen: TerminalScreen
    @Binding var keyboard: Bool
    let compose: () -> Void
    let composable: Bool
    let draftWaiting: Bool
    /// covered is compose open over the pane, which takes every key until it closes.
    var covered = false
    @State private var repeater: KeyRepeat?
    @State private var pasteRefused = false

    var body: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                Group {
                    button("esc") { screen.input.key(.escape) }
                    button("tab") { screen.input.key(.tab) }
                    button("^C") { screen.input.key(.ctrl("c")) }
                    Button { screen.input.ctrlLatched.toggle() } label: {
                        KeyFace(pressed: screen.input.ctrlLatched) { Text("ctrl").font(.system(.callout, design: .monospaced)) }
                    }
                    .buttonStyle(KeyPress())
                    .accessibilityLabel("ctrl")
                    .accessibilityAddTraits(screen.input.ctrlLatched ? .isSelected : [])
                    .accessibilityIdentifier("key-ctrl")
                    button("⇧tab") { screen.input.key(.shiftTab) }
                    button("paste", system: "doc.on.clipboard") {
                        screen.onInput()
                        if let text = UIPasteboard.general.string, screen.input.paste(text) == .refused { pasteRefused = true }
                    }
                }
                .disabled(!typable)
                button("compose", system: "square.and.pencil", action: compose)
                    .overlay(alignment: .topTrailing) { if draftWaiting { DraftDot() } }
                    .accessibilityValue(draftWaiting ? "Draft waiting" : "")
                    .disabled(!composable)
            }
            GridRow {
                button("keyboard", system: keyboard ? "keyboard.chevron.compact.down" : "keyboard") { keyboard.toggle() }
                ArrowKey(key: .left, name: "left", repeater: repeater, send: { screen.input.key($0) })
                ArrowKey(key: .up, name: "up", repeater: repeater, send: { screen.input.key($0) })
                ArrowKey(key: .down, name: "down", repeater: repeater, send: { screen.input.key($0) })
                ArrowKey(key: .right, name: "right", repeater: repeater, send: { screen.input.key($0) })
                button("return", system: "return") { screen.input.key(.enter) }
                    .gridCellColumns(2)
            }
            .disabled(!typable)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .onAppear { repeater = repeater ?? KeyRepeat(send: { [screen] in screen.input.key($0) }, isOpen: { [screen] in screen.open }) }
        .onDisappear { repeater?.stop() }
        .onChange(of: screen.open) { if !screen.open { repeater?.stop() } }
        .onChange(of: covered) { if covered { repeater?.stop() } }
        .alert("Not pasted", isPresented: $pasteRefused) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(PasteOutcome.refusal)
        }
    }

    private var typable: Bool { screen.open && !covered }

    private func button(_ title: String, system: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            KeyFace(pressed: false) {
                if let system { Image(systemName: system) } else { Text(title).font(.system(.callout, design: .monospaced)) }
            }
        }
        .buttonStyle(KeyPress())
        .accessibilityLabel(title)
        .accessibilityIdentifier("key-\(title)")
    }
}

/// ArrowKey sends its arrow on touch down and repeats it while held; VoiceOver activation sends it once.
private struct ArrowKey: View {
    let key: PaneKey
    let name: String
    let repeater: KeyRepeat?
    let send: (PaneKey) -> Void
    // resets on cancellation as well as on the end, which onEnded alone misses
    @GestureState private var touching = false
    // one press per touch: a later drag update must not take the repeat back from another finger's arrow
    @State private var pressed = false

    var body: some View {
        KeyFace(pressed: repeater?.held == key) { Image(systemName: "arrow.\(name)") }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touching) { _, touching, _ in touching = true }
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    repeater?.press(key)
                }
                .onEnded { _ in lift() })
            .onChange(of: touching) { if !touching { lift() } }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { send(key) }
            .accessibilityIdentifier("key-\(name)")
    }

    private func lift() {
        pressed = false
        repeater?.release(key)
    }
}

/// KeyFace is the look every key in the row shares: the full width of its grid cells, the tint on a filled rounded key.
private struct KeyFace<Content: View>: View {
    let pressed: Bool
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        content
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(.tint)
            .background(pressed ? AnyShapeStyle(Color.accentColor.opacity(0.4)) : AnyShapeStyle(.fill.tertiary),
                        in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? 1 : 0.35)
            .contentShape(Rectangle())
    }
}

/// KeyPress dims a key while it is held.
private struct KeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}
