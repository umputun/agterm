import Foundation

/// CodexTitleState is what Codex's TUI says in its pane's title: a braille spinner frame leads it while a turn runs,
/// `[ ! ]` and `[ . ]` alternate ahead of "Action Required" while it waits on the user, and neither leads it otherwise.
/// A `codex` attached to the shared app-server daemon runs its hooks in the daemon, which cannot name the pane, so
/// the title is the only per-pane signal it gives. A `tui.terminal_title` without the spinner item leaves only `ready`.
public enum CodexTitleState: String, Sendable, Equatable {
    case working, blocked, ready

    static let blockedMarkers = ["[ ! ] ", "[ . ] "]

    public init(title: String) {
        let scalars = title.unicodeScalars
        if let first = scalars.first, (0x2800...0x28FF).contains(first.value) {
            self = .working
        } else if Self.blockedMarkers.contains(where: title.hasPrefix) {
            self = .blocked
        } else {
            self = .ready
        }
    }

    /// The status a change from `previous` to this state reports, nil for none: a turn starting or waiting reports
    /// it, and one ending after either reports `completed`, cleared on the next visit as the hooks' Stop is.
    public func status(after previous: CodexTitleState?) -> AgentIndicator? {
        guard self != previous else { return nil }
        switch self {
        case .working: return AgentIndicator(status: .active, blink: true)
        case .blocked: return AgentIndicator(status: .blocked)
        case .ready: return previous == nil ? nil : AgentIndicator(status: .completed, autoReset: true)
        }
    }
}

/// CodexTitlePane is one pane's title source while the app's sampler sees `codex` in it.
struct CodexTitlePane: Equatable {
    /// state is the title's last state, nil before the pane's first submitted prompt.
    var state: CodexTitleState?
    /// armed is set by a submit typed into the pane: before one, a spinner is Codex booting its MCP servers, not a turn.
    var armed = false
    /// hooksReport is set by a `session.status` write from the pane, which a `codex --no-daemon` hook makes, and
    /// hands the pane to the hooks until codex leaves it.
    var hooksReport = false
}
