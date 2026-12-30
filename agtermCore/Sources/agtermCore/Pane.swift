import Foundation
import Observation

/// Pane is one part of a session's layout: a leaf shows a terminal, a split divides its space between two leaves.
/// A session's root pane has the session's ID and stays when a split opens or collapses. Child IDs name layout only and
/// never leave this process: callers address a terminal by its `TerminalBlock.id`.
@Observable
@MainActor
final class Pane: Identifiable {
    enum Body {
        case terminal(TerminalBlock)
        case split(PaneSplit)
    }

    let id: UUID
    private(set) var body: Body
    // the layout defaults live here rather than on `PaneSplit`, since a restore and an axis choice set them before a
    // split exists
    var axis: SplitAxis = .leftRight
    var splitFocused = false
    @ObservationIgnored var ratio: Double?

    init(id: UUID = UUID(), terminal: TerminalBlock) {
        self.id = id
        self.body = .terminal(terminal)
    }

    /// terminal is a leaf's block, or a split's first one.
    var terminal: TerminalBlock {
        switch body {
        case .terminal(let block): return block
        case .split(let split): return split.first.terminal
        }
    }

    var split: PaneSplit? {
        guard case .split(let split) = body else { return nil }
        return split
    }

    var untrackedTerminal: TerminalBlock {
        switch _body {
        case .terminal(let block): return block
        case .split(let split): return split.untrackedFirst.untrackedTerminal
        }
    }

    var untrackedSplit: PaneSplit? {
        guard case .split(let split) = _body else { return nil }
        return split
    }

    /// prepareSplit moves the leaf's block into a first child beside a second holding `block`, not open yet.
    func prepareSplit(with block: TerminalBlock) {
        guard case .terminal(let current) = _body else { preconditionFailure("the session already has a split terminal") }
        body = .split(PaneSplit(first: Pane(terminal: current), second: Pane(terminal: block)))
    }

    /// collapse drops both children and shows `block` here.
    func collapse(to block: TerminalBlock) {
        body = .terminal(block)
    }

    /// replaceTerminal puts `block` where `terminal` was, leaving the other child alone.
    func replaceTerminal(_ block: TerminalBlock) {
        if let split = untrackedSplit {
            split.untrackedFirst.replaceTerminal(block)
        } else {
            body = .terminal(block)
        }
    }
}

/// PaneSplit is a split pane's two children, always both present.
@Observable
@MainActor
final class PaneSplit {
    /// State is whether the split is open and on screen. A prepared one has its terminal but is not open: it is no split
    /// to the user, a save or another host yet. A hidden one is open but off screen, and may never have been shown.
    enum State {
        case prepared, visible, hidden
    }

    private(set) var first: Pane
    private(set) var second: Pane
    var state = State.prepared

    var untrackedFirst: Pane { _first }
    var untrackedSecond: Pane { _second }

    init(first: Pane, second: Pane) {
        self.first = first
        self.second = second
    }

    func swapChildren() {
        // observers run synchronously: one of `second` already sees the new first child
        let former = _first
        first = _second
        second = former
    }
}
