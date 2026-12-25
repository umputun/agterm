import Foundation
import Observation

/// TerminalInput turns what the phone types into writes to the pane: one write per key, and typed or pasted text never
/// in the same write as a Return. Claude Code reads a long text and its Return arriving together as a paste and does
/// not submit it (agterm #679).
@MainActor
@Observable
final class TerminalInput {
    /// send is nil while input is closed; nothing typed then is kept for later.
    @ObservationIgnored var send: ((Data) -> Void)?
    /// gesture carries a drag the program takes; open and closed with `send`, but never counted as typing.
    @ObservationIgnored var gesture: ((Data) -> Void)?
    /// ctrlLatched is consumed even by a paste or text that cannot form a chord; the key row's ctrl shows and sets it.
    var ctrlLatched = false {
        didSet { if ctrlLatched != oldValue { latchChanged() } }
    }
    @ObservationIgnored var latchChanged: () -> Void = {}
    /// settle ends a word the keyboard is still composing before anything else goes out, nil for a paste. It answers
    /// whether that used the key up.
    @ObservationIgnored var settle: (PaneKey?) -> Bool = { _ in false }
    @ObservationIgnored private let terminal: () -> VTerminal?

    init(terminal: @escaping () -> VTerminal?) {
        self.terminal = terminal
    }

    /// insert sends keyboard text, splitting each line break off as its own Return.
    func insert(_ text: String) {
        if ctrlLatched, text.count == 1, let typed = text.first {
            if typed.isNewline { return key(.enter) }
            if let ascii = typed.asciiValue, (0x20..<0x7f).contains(ascii) { return key(.ctrl(typed)) }
        }
        ctrlLatched = false
        for write in Self.writes(text, enter: encoded(.enter)) { send?(write) }
    }

    func key(_ key: PaneKey) {
        guard !settle(key) else { return }
        let bytes = terminal()?.encode(key, ctrl: ctrlLatched) ?? Data()
        ctrlLatched = false
        guard !bytes.isEmpty else { return }
        send?(bytes)
    }

    /// paste writes `text` as one paste and answers whether it went out.
    @discardableResult
    func paste(_ text: String) -> PasteOutcome {
        ctrlLatched = false
        guard let send, let terminal = terminal() else { return .closed }
        guard let bytes = terminal.paste(text) else { return .refused }
        if !bytes.isEmpty {
            _ = settle(nil)
            send(bytes)
        }
        return .sent
    }

    /// scrollRoute is where a drag goes now; closed input leaves every drag to the local viewport.
    var scrollRoute: ScrollRoute {
        gesture == nil ? .local : terminal()?.scrollRoute ?? .local
    }

    /// scroll sends a drag of `delta` rows to the program when its modes take it, and answers whether they did; false
    /// leaves the drag to the local viewport, as does closed input.
    func scroll(_ delta: Int, at cell: TerminalSelection.Point) -> Bool {
        guard let gesture, let bytes = terminal()?.scrollInput(delta, at: cell) else { return false }
        if !bytes.isEmpty { gesture(bytes) }
        return true
    }

    private func encoded(_ key: PaneKey) -> Data {
        terminal()?.encode(key) ?? Data()
    }

    /// writes splits keyboard text into its writes: each run of text, then each line break as `enter` on its own.
    nonisolated static func writes(_ text: String, enter: Data) -> [Data] {
        var writes: [Data] = []
        var run = ""
        for character in text {
            guard character.isNewline else {
                run.append(character)
                continue
            }
            if !run.isEmpty { writes.append(Data(run.utf8)) }
            run = ""
            writes.append(enter)
        }
        if !run.isEmpty { writes.append(Data(run.utf8)) }
        return writes
    }
}

enum PasteOutcome {
    case sent
    case closed
    case refused

    static let refusal = "The text has line breaks, and the program here did not ask for a paste, so each line would run as typed."
}
