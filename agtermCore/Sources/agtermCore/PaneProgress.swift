import Foundation
import Observation

/// ProgressState is the state of a terminal's OSC 9;4 report; `set` and `indeterminate` both mean running.
public enum ProgressState: String, Codable, Sendable {
    case set, error, indeterminate, pause

    var running: Bool { self == .set || self == .indeterminate }
}

/// PaneProgress is one pane's latest OSC 9;4 report. `percent` is nil for indeterminate, and for an error or
/// pause report that carried no number.
public struct PaneProgress: Equatable, Sendable {
    public let state: ProgressState
    public let percent: Int?

    public init(state: ProgressState, percent: Int?) {
        self.state = state
        self.percent = percent
    }

    /// init(mirroredState:percent:) reads an origin's mirrored report, nil for a state this build does not know or a
    /// percent a `session.progress` write would refuse.
    init?(mirroredState state: String, percent: Int?) {
        guard let state = ProgressState(rawValue: state), percent.map((0...100).contains) ?? true else { return nil }
        switch state {
        case .set: guard percent != nil else { return nil }
        case .indeterminate: guard percent == nil else { return nil }
        case .pause, .error: break
        }
        self.init(state: state, percent: percent)
    }
}

/// ProgressReport is libghostty's progress action: a report to apply, or the pane's removal.
public enum ProgressReport: Equatable, Sendable {
    case remove
    case update(PaneProgress)

    /// Maps `ghostty_action_progress_report_s`: state 0 remove, 1 set, 2 error, 3 indeterminate, 4 pause, and
    /// `progress` -1 when absent. A set report without a number counts as 0%. Nil for an unknown state.
    public init?(state: Int, progress: Int) {
        let percent = progress < 0 ? nil : min(progress, 100)
        switch state {
        case 0: self = .remove
        case 1: self = .update(PaneProgress(state: .set, percent: percent ?? 0))
        case 2: self = .update(PaneProgress(state: .error, percent: percent))
        case 3: self = .update(PaneProgress(state: .indeterminate, percent: nil))
        case 4: self = .update(PaneProgress(state: .pause, percent: percent))
        default: return nil
        }
    }
}

/// ProgressTransition is what a `progress` event reports: the change a report or a clear made to its pane.
enum ProgressTransition: String, Codable, Sendable {
    case started, resumed, paused, error, cleared

    /// between is the transition from `old` to `new`, nil when the pane stays in the same kind of state.
    static func between(_ old: ProgressState?, _ new: ProgressState) -> ProgressTransition? {
        switch new {
        case .error: return old == .error ? nil : .error
        case .pause: return old == .pause ? nil : .paused
        case .set, .indeterminate:
            guard let old else { return .started }
            return old.running ? nil : .resumed
        }
    }
}

/// ProgressClearReason says why a terminal's report went away. A terminal full reset arrives from libghostty as
/// the same remove an explicit `OSC 9;4;0` sends, so both are `remove`.
public enum ProgressClearReason: String, Codable, Sendable {
    case remove, expired, exited, closed, replaced, disabled
    case linkLost = "link-lost"
}

/// ProgressBook holds every terminal's report, keyed by the reporting surface's `progressToken`, which follows the
/// surface through a swap or promotion. Only `published` is observed: deadlines and queued percents change
/// on every report and must not drive the sidebar at the producer's rate.
@Observable
@MainActor
final class ProgressBook {
    /// The shortest gap between two percent-only publications of one pane.
    static let publishInterval: TimeInterval = 0.1
    /// How long a report stays without a newer one, as upstream Ghostty's macOS app keeps it.
    static let lifetime: TimeInterval = 15

    struct Entry: Equatable {
        let session: UUID
        var pane: TerminalZoomSurface?
        var pending: PaneProgress?
        var publishedAt: Date
        var deadline: Date
    }

    private(set) var published: [String: PaneProgress] = [:]
    @ObservationIgnored private var entries: [String: Entry] = [:]

    /// report records `progress` for `token` and returns the transition it made. A state change publishes at
    /// once and drops a queued percent; a percent-only change publishes at most once per `publishInterval`,
    /// the latest one queued for `tick`. Every report sets the deadline `lifetime` from `now`, an unchanged one
    /// included; a shorter `lifetime` carries a mirrored report's remaining time.
    func report(_ progress: PaneProgress, token: String, session: UUID, pane: TerminalZoomSurface?, now: Date,
                lifetime: TimeInterval = ProgressBook.lifetime) -> ProgressTransition? {
        var entry = entries[token] ?? Entry(session: session, pane: pane, pending: nil, publishedAt: .distantPast, deadline: now)
        entry.deadline = now.addingTimeInterval(lifetime)
        entry.pane = pane ?? entry.pane
        defer { entries[token] = entry }
        let old = published[token]
        guard let old, old.state == progress.state else {
            entry.pending = nil
            entry.publishedAt = now
            published[token] = progress
            return ProgressTransition.between(old?.state, progress.state)
        }
        if progress == old {
            entry.pending = nil
        } else if now.timeIntervalSince(entry.publishedAt) >= Self.publishInterval {
            entry.pending = nil
            entry.publishedAt = now
            published[token] = progress
        } else {
            entry.pending = progress
        }
        return nil
    }

    /// remove drops `token`'s report, published and queued, and returns its entry, nil when it had none.
    @discardableResult func remove(_ token: String) -> Entry? {
        guard let entry = entries.removeValue(forKey: token) else { return nil }
        published[token] = nil
        return entry
    }

    /// tick publishes each queued percent whose interval has passed, then removes and returns the reports whose
    /// deadline has.
    func tick(now: Date) -> [(token: String, entry: Entry)] {
        var expired: [(token: String, entry: Entry)] = []
        for (token, entry) in entries {
            if entry.deadline <= now {
                expired.append((token, entry))
                continue
            }
            guard let pending = entry.pending, now >= entry.publishedAt.addingTimeInterval(Self.publishInterval) else { continue }
            published[token] = pending
            entries[token]?.pending = nil
            entries[token]?.publishedAt = now
        }
        expired.forEach { remove($0.token) }
        return expired
    }

    /// nextWake is the earliest queued publication or deadline, nil with no report held.
    var nextWake: Date? {
        entries.values.flatMap { entry in
            [entry.deadline] + (entry.pending == nil ? [] : [entry.publishedAt.addingTimeInterval(Self.publishInterval)])
        }.min()
    }

    /// current is `token`'s newest report, a queued percent included, with its deadline; nil when it holds none.
    func current(_ token: String) -> (progress: PaneProgress, deadline: Date)? {
        guard let entry = entries[token], let progress = entry.pending ?? published[token] else { return nil }
        return (progress, entry.deadline)
    }

    /// tokens are the pane tokens holding a report for `session`.
    func tokens(of session: UUID) -> [String] {
        entries.filter { $0.value.session == session }.map(\.key)
    }

    /// allTokens are the pane tokens holding a report in any session.
    var allTokens: [String] { Array(entries.keys) }
}

/// ControlPaneProgress is one pane's entry in a session node's `progress` read-back.
public struct ControlPaneProgress: Codable, Sendable, Equatable {
    /// pane is the reporting terminal's current slot: `left`, `right`, `scratch`, `overlay`, `overlay-left`,
    /// `overlay-right` or `overlay-scratch`.
    public let pane: String
    public let state: String
    public let percent: Int?

    public init(pane: String, state: String, percent: Int?) {
        self.pane = pane
        self.state = state
        self.percent = percent
    }
}

/// ShownProgress is the report a session row shows and the terminal that sent it.
public struct ShownProgress: Equatable, Sendable {
    public let pane: TerminalZoomSurface
    public let progress: PaneProgress

    public init(pane: TerminalZoomSurface, progress: PaneProgress) {
        self.pane = pane
        self.progress = progress
    }

    /// label is the row's tooltip and accessibility value, such as "left: 42%" or "overlay: in progress".
    public var label: String {
        let percent = progress.percent.map { " \($0)%" } ?? ""
        let state = switch progress.state {
        case .set: (progress.percent ?? 0).description + "%"
        case .indeterminate: "in progress"
        case .error: "error" + percent
        case .pause: "paused" + percent
        }
        return "\(pane.rawValue): \(state)"
    }
}
