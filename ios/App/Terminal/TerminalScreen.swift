import agtermCore
import Foundation
import Observation

/// TerminalScreen is what one pane view shows and sends: its terminal, replaced with a fresh one for every attach since
/// each attach starts with a snapshot, and the input that writes to it.
@MainActor
@Observable
final class TerminalScreen {
    private(set) var terminal: VTerminal
    /// open is whether typed input reaches the pane.
    private(set) var open = false
    @ObservationIgnored let input: TerminalInput
    /// redraw is the view's, told after every change to the terminal's contents.
    @ObservationIgnored var redraw: () -> Void = {}
    /// onInput is the view's, told before each typed write and each paste attempt.
    @ObservationIgnored var onInput: () -> Void = {}
    /// replies gets the terminal's own answers to queries; nil answers nothing. Kept apart from typed input: the pane's
    /// current leader answers even while the keyboard is closed.
    @ObservationIgnored var replies: ((Data) -> Void)? {
        didSet { terminal.onReply = replies }
    }
    /// appearance is the host's terminal look, kept across attaches and applied to every fresh terminal.
    @ObservationIgnored var appearance: PresentationAppearance? {
        didSet {
            guard appearance != oldValue else { return }
            terminal.apply(appearance)
            redraw()
        }
    }
    /// titles gets every title the stream sets, in parse order.
    @ObservationIgnored var titles: ((String) -> Void)? {
        didSet { terminal.onTitle = titles }
    }

    init(cols: Int = 80, rows: Int = 24) {
        let terminal = VTerminal(cols: cols, rows: rows)
        self.terminal = terminal
        var current: () -> VTerminal? = { nil }
        input = TerminalInput { current() }
        current = { [weak self] in self?.terminal }
    }

    /// reset starts a fresh terminal at the attach's grid, keeping the callbacks.
    func reset(cols: Int, rows: Int) {
        terminal = VTerminal(cols: cols, rows: rows)
        terminal.apply(appearance)
        terminal.onReply = replies
        terminal.onTitle = titles
        redraw()
    }

    func resize(cols: Int, rows: Int) {
        terminal.resize(cols: cols, rows: rows)
        redraw()
    }

    func feed(_ data: Data) {
        terminal.feed(data)
        redraw()
    }

    /// openInput lets typed input reach `typed` and a drag the program takes reach `gesture`; only typing returns the
    /// viewport to the bottom. Until it opens, typing is dropped and a drag scrolls locally.
    func openInput(typed: @escaping (Data) -> Void, gesture: @escaping (Data) -> Void) {
        input.send = { [weak self] data in
            self?.onInput()
            self?.terminal.scrollToBottom()
            self?.redraw()
            typed(data)
        }
        input.gesture = gesture
        open = true
    }

    func closeInput() {
        input.send = nil
        input.gesture = nil
        open = false
        input.ctrlLatched = false
    }
}
