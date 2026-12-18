import Foundation

/// SnoozeWakeMode is what a snoozed session does when it needs the user. Raw values are the public names on the CLI,
/// in `tree` and in settings, so they never change once released.
public enum SnoozeWakeMode: String, Sendable, CaseIterable, Codable {
    /// quiet stays hidden and silent until the return time or an unsnooze.
    case quiet = "never"
    /// whileBlocked shows the session for the episode, then hides it again.
    case whileBlocked = "while-blocked"
    /// onBlocked ends the snooze when the episode starts.
    case onBlocked = "on-blocked"
}

/// SessionSnooze is a session's own snooze: when it returns and what it does when it needs the user.
public struct SessionSnooze: Equatable, Sendable {
    public var until: Date
    public var mode: SnoozeWakeMode

    public init(until: Date, mode: SnoozeWakeMode) {
        self.until = until
        self.mode = mode
    }

    /// presets are the durations every snooze menu offers, by CLI name; 1d is 24 hours.
    public static let presets: [(name: String, seconds: TimeInterval)] = [
        ("1h", 3600), ("4h", 4 * 3600), ("8h", 8 * 3600), ("1d", 86400), ("2d", 2 * 86400), ("1w", 7 * 86400),
    ]

    /// preset is a CLI preset's duration, nil for any other name.
    public static func preset(_ name: String) -> TimeInterval? {
        presets.first { $0.name == name }?.seconds
    }
}

/// SnoozeWire is a session's snooze as a host's catalog publishes it to the phone and as a remote window saves it:
/// its own return time and mode, and whether its episode shows it. A clear travels as a value with no `until`, so the
/// phone tells it from a host that sends none.
public struct SnoozeWire: Codable, Equatable, Sendable {
    public var until: Double?
    public var mode: String?
    public var showing: Bool

    public init(until: Double? = nil, mode: String? = nil, showing: Bool = false) {
        self.until = until
        self.mode = mode
        self.showing = showing
    }

    @MainActor
    public init(of session: Session) {
        self.init(until: session.snooze?.until.timeIntervalSince1970, mode: session.snooze?.mode.rawValue,
                  showing: session.snoozeShowing)
    }

    /// snooze is the session's own snooze it carries; an unknown mode reads as quiet.
    var snooze: SessionSnooze? {
        guard let until, until.isFinite else { return nil }
        return SessionSnooze(until: Date(timeIntervalSince1970: until), mode: mode.flatMap(SnoozeWakeMode.init(rawValue:)) ?? .quiet)
    }
}

extension SessionSnapshot {
    /// restoredSnooze is the saved snooze, nil without a return time; an unknown mode restores as quiet.
    var restoredSnooze: SessionSnooze? {
        guard let snoozedUntil, snoozedUntil.isFinite else { return nil }
        return SessionSnooze(until: Date(timeIntervalSince1970: snoozedUntil),
                             mode: snoozeMode.flatMap(SnoozeWakeMode.init(rawValue:)) ?? .quiet)
    }
}
