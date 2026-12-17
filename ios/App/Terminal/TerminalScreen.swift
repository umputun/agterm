import agtermCore
import Foundation
import Observation
import UIKit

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
    /// appearance is the host's terminal look, kept across attaches; nil or `.empty` leaves the phone's own.
    @ObservationIgnored var appearance: PresentationAppearance? {
        didSet {
            guard appearance != oldValue else { return }
            restyle()
            redraw()
        }
    }
    @ObservationIgnored var systemDark = true {
        didSet {
            guard systemDark != oldValue else { return }
            restyle()
            redraw()
        }
    }
    private(set) var look = PresentationAppearance.empty
    /// hostDark is whether the host's look is dark, nil while the terminal draws the phone's own; the pane follows it.
    private(set) var hostDark: Bool?
    /// restyled is the pane's, told after every change of `look` so its pages take it too.
    @ObservationIgnored var restyled: () -> Void = {}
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
        restyle()
    }

    private func restyle() {
        let host = appearance.flatMap { $0 == .empty ? nil : $0 }
        let next = host ?? .phone(dark: systemDark)
        terminal.apply(next)
        // programs choose colors for the Mac's background, so they need raising only where the phone brings its own
        terminal.readable = host == nil
        // from the host's own background: the terminal's reflects a program's OSC 11 too
        hostDark = host.map { UIColor(agtermHex: $0.background ?? "")?.isDark ?? true }
        guard next != look else { return }
        look = next
        restyled()
    }

    /// reset starts a fresh terminal at the attach's grid, keeping the callbacks.
    func reset(cols: Int, rows: Int) {
        terminal = VTerminal(cols: cols, rows: rows)
        restyle()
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
