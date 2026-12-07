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
    /// pasteRefused is set when the last paste had line breaks the program did not ask to take as a paste.
    var pasteRefused = false
    @ObservationIgnored let input: TerminalInput
    /// redraw is the view's, told after every change to the terminal's contents.
    @ObservationIgnored var redraw: () -> Void = {}
    /// replies gets the terminal's own answers to queries; nil answers nothing. Kept apart from typed input: the pane's
    /// current leader answers even while the keyboard is closed.
    @ObservationIgnored var replies: ((Data) -> Void)? {
        didSet { terminal.onReply = replies }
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
        input.refused = { [weak self] in self?.pasteRefused = true }
    }

    /// reset starts a fresh terminal at the attach's grid, keeping the callbacks.
    func reset(cols: Int, rows: Int) {
        terminal = VTerminal(cols: cols, rows: rows)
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

    /// openInput lets typed input reach `send`; nil closes it, and what is typed while closed is dropped.
    func openInput(_ send: ((Data) -> Void)?) {
        input.send = send.map { send in
            { [weak self] data in
                self?.terminal.scrollToBottom()
                self?.redraw()
                send(data)
            }
        }
        open = send != nil
        if send == nil { input.ctrlLatched = false }
    }
}
