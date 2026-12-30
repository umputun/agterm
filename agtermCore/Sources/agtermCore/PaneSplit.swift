import Foundation
import Observation

/// PaneSplit is a session's pane layout, kept for the session's whole life: its main pane and an optional second.
@Observable
@MainActor
final class PaneSplit {
    /// State is whether the split is open and on screen. A closed one with a second terminal is prepared: it is no split
    /// to the user, a save or another host yet. A hidden one is open but off screen, and may never have been shown.
    enum State {
        case closed, visible, hidden
    }

    // observed through the projections below: a page's load or search report must not wake readers of the terminals
    @ObservationIgnored private var firstPane: Pane
    @ObservationIgnored private var secondPane: Pane?
    /// state is `closed` whenever there is no second terminal.
    private(set) var state = State.closed
    var axis: SplitAxis = .leftRight
    var focused = false
    @ObservationIgnored var ratio: Double?

    var first: TerminalBlock {
        access(keyPath: \.first)
        return firstPane.terminal
    }
    var second: TerminalBlock? {
        access(keyPath: \.second)
        return secondPane?.terminal
    }
    var firstOverlay: PaneOverlay? {
        access(keyPath: \.firstOverlay)
        return firstPane.overlay.overlay
    }
    var secondOverlay: PaneOverlay? {
        access(keyPath: \.secondOverlay)
        return secondPane?.overlay.overlay
    }

    var untrackedFirst: TerminalBlock { firstPane.terminal }
    var untrackedSecond: TerminalBlock? { secondPane?.terminal }

    init(first: TerminalBlock, second: TerminalBlock? = nil) {
        firstPane = Pane(terminal: first)
        secondPane = second.map { Pane(terminal: $0) }
    }

    func prepare(_ block: TerminalBlock) {
        precondition(secondPane == nil, "the session already has a split terminal")
        withMutation(keyPath: \.second) { secondPane = Pane(terminal: block) }
    }

    /// Install a fully configured terminal before publishing the open state. Restores and remote
    /// layouts can start hidden without first showing the pane or taking keyboard focus.
    func install(_ block: TerminalBlock, shown: Bool, axis: SplitAxis, focused: Bool = false) {
        precondition(secondPane == nil, "the session already has a split terminal")
        self.axis = axis
        self.focused = focused
        withMutation(keyPath: \.second) { secondPane = Pane(terminal: block) }
        move(to: shown ? .visible : .hidden)
    }

    func show() { move(to: .visible) }

    func hide() {
        if _state == .visible { move(to: .hidden) }
    }

    /// open makes a prepared split hidden, and leaves an open one as it is.
    func open() {
        if _state == .closed { move(to: .hidden) }
    }

    /// close leaves the second terminal prepared.
    func close() { move(to: .closed) }

    /// replaceFirst puts another terminal in the main pane, under the same overlay.
    func replaceFirst(_ block: TerminalBlock) {
        withMutation(keyPath: \.first) { firstPane.replaceTerminal(block) }
    }

    func swap() {
        guard let next = secondPane else { return }
        replacePanes(first: next, second: firstPane)
    }

    /// promote drops the first pane for the second, closing the split before an observer can see one pane twice.
    /// The first pane's overlay must be torn down already.
    func promote() {
        guard let survivor = secondPane else { return }
        close()
        replacePanes(first: survivor, second: nil)
    }

    /// release drops the second pane, whose overlay must be torn down already.
    func release() {
        guard let released = secondPane else { return }
        close()
        withMutation(keyPath: \.second) { secondPane = nil }
        if released.overlay.content != nil { withMutation(keyPath: \.secondOverlay) {} }
    }

    /// setOverlay changes what covers `pane`, keeping the surface when `overlay` is the same opening. A pane that does
    /// not exist takes nothing.
    func setOverlay(_ overlay: PaneOverlay?, pane: OverlayPane) {
        guard let slot = slot(pane) else { return }
        let current = slot.overlay
        guard current != overlay || current?.mountID != overlay?.mountID else { return }
        switch pane {
        case .left: withMutation(keyPath: \.firstOverlay) { firstPane.overlay.set(overlay) }
        case .right: withMutation(keyPath: \.secondOverlay) { _ = secondPane?.overlay.set(overlay) }
        }
    }

    func overlaySurface(_ pane: OverlayPane) -> (any TerminalSurface)? { slot(pane)?.terminal?.surface }

    /// setOverlaySurface is unobserved, since a view assigns its surface while it updates. Without a program overlay
    /// there is nothing to hold `surface`, so it is dropped.
    func setOverlaySurface(_ surface: (any TerminalSurface)?, pane: OverlayPane) {
        slot(pane)?.terminal?.surface = surface
    }

    func overlayExitCode(_ pane: OverlayPane) -> Int? { slot(pane)?.exitCode }

    /// setOverlayExitCode is unobserved and needs no overlay: a program that ran on a viewer leaves its code here.
    func setOverlayExitCode(_ code: Int?, pane: OverlayPane) {
        switch pane {
        case .left: firstPane.overlay.exitCode = code
        case .right: secondPane?.overlay.exitCode = code
        }
    }

    /// promoteOverlay moves the second pane's overlay slot to the first, whose own must be torn down already.
    func promoteOverlay() {
        guard let moved = secondPane?.overlay else { return }
        withMutation(keyPath: \.firstOverlay) {
            firstPane.overlay = moved
            secondPane?.overlay = OverlaySlot()
        }
        withMutation(keyPath: \.secondOverlay) {}
    }

    private func slot(_ pane: OverlayPane) -> OverlaySlot? {
        pane == .left ? firstPane.overlay : secondPane?.overlay
    }

    /// replacePanes stores both panes at once, so no observer sees one pane twice. Observers run synchronously: one of
    /// the second pane already sees the new first.
    private func replacePanes(first: Pane, second: Pane?) {
        let movesOverlay = firstPane.overlay.content != nil || secondPane?.overlay.content != nil
        withMutation(keyPath: \.first) {
            firstPane = first
            secondPane = second
        }
        withMutation(keyPath: \.second) {}
        guard movesOverlay else { return }
        withMutation(keyPath: \.firstOverlay) {}
        withMutation(keyPath: \.secondOverlay) {}
    }

    private func move(to state: State) {
        guard _state != state else { return }
        precondition(state == .closed || secondPane != nil, "an open split needs a second terminal")
        self.state = state
    }
}
