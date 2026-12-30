import Foundation
import Observation

/// PaneSplit is a session's terminal layout, kept for the session's whole life: its main terminal and an optional second.
@Observable
@MainActor
final class PaneSplit {
    /// State is whether the split is open and on screen. A closed one with a second terminal is prepared: it is no split
    /// to the user, a save or another host yet. A hidden one is open but off screen, and may never have been shown.
    enum State {
        case closed, visible, hidden
    }

    private(set) var first: TerminalBlock
    private(set) var second: TerminalBlock?
    /// state is `closed` whenever there is no second terminal.
    private(set) var state = State.closed
    var axis: SplitAxis = .leftRight
    var focused = false
    @ObservationIgnored var ratio: Double?

    var untrackedFirst: TerminalBlock { _first }
    var untrackedSecond: TerminalBlock? { _second }

    init(first: TerminalBlock, second: TerminalBlock? = nil) {
        self.first = first
        self.second = second
    }

    func prepare(_ block: TerminalBlock) {
        precondition(_second == nil, "the session already has a split terminal")
        second = block
    }

    /// Install a fully configured terminal before publishing the open state. Restores and remote
    /// layouts can start hidden without first showing the pane or taking keyboard focus.
    func install(_ block: TerminalBlock, shown: Bool, axis: SplitAxis, focused: Bool = false) {
        precondition(_second == nil, "the session already has a split terminal")
        self.axis = axis
        self.focused = focused
        second = block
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

    func replaceFirst(_ block: TerminalBlock) {
        first = block
    }

    func swap() {
        guard let next = _second else { return }
        let former = _first
        // observers run synchronously: one of `second` already sees the new first terminal
        first = next
        second = former
    }

    /// promote drops the first terminal for the second, closing the split before an observer can see one terminal twice.
    func promote() {
        guard let survivor = _second else { return }
        close()
        first = survivor
        second = nil
    }

    func release() {
        guard _second != nil else { return }
        close()
        second = nil
    }

    private func move(to state: State) {
        guard _state != state else { return }
        precondition(state == .closed || _second != nil, "an open split needs a second terminal")
        self.state = state
    }
}
