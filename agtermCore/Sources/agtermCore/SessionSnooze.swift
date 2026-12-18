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

/// SnoozeWire is a session's snooze as its origin publishes it to viewers: its own return time and mode, and whether
/// its episode shows it. A clear travels as a value with no `until`, so a viewer tells it from a peer that sends none.
public struct SnoozeWire: Codable, Equatable, Sendable {
    public var until: Double?
    public var mode: String?
    public var showing: Bool
    /// parentUntil, parentMode and parentShowing are the snooze the session inherits from its parent on the origin, sent
    /// to an attached viewer, whose grouping may differ; a nil `parentShowing` means the origin does not say.
    public var parentUntil: Double?
    public var parentMode: String?
    public var parentShowing: Bool?

    public init(until: Double? = nil, mode: String? = nil, showing: Bool = false, parentUntil: Double? = nil,
                parentMode: String? = nil, parentShowing: Bool? = nil) {
        self.until = until
        self.mode = mode
        self.showing = showing
        self.parentUntil = parentUntil
        self.parentMode = parentMode
        self.parentShowing = parentShowing
    }

    @MainActor
    public init(of session: Session) {
        self.init(until: session.snooze?.until.timeIntervalSince1970, mode: session.snooze?.mode.rawValue,
                  showing: session.snoozeShowing)
    }

    /// init(of:parent:) carries `parent`'s snooze as well, an explicit none for a session with no parent.
    @MainActor
    public init(of session: Session, parent: Session?) {
        self.init(of: session)
        parentUntil = parent?.snooze?.until.timeIntervalSince1970
        parentMode = parent?.snooze?.mode.rawValue
        parentShowing = parent?.snoozeShowing ?? false
    }

    /// inherited is the parent snooze the origin reports, an empty one for none; nil when the origin does not say.
    var inherited: MirroredParentSnooze? {
        parentShowing.map { MirroredParentSnooze(snooze: Self.snooze(until: parentUntil, mode: parentMode), showing: $0) }
    }

    /// snooze is the session's own snooze it carries; an unknown mode reads as quiet.
    var snooze: SessionSnooze? { Self.snooze(until: until, mode: mode) }

    private static func snooze(until: Double?, mode: String?) -> SessionSnooze? {
        guard let until, until.isFinite else { return nil }
        return SessionSnooze(until: Date(timeIntervalSince1970: until), mode: mode.flatMap(SnoozeWakeMode.init(rawValue:)) ?? .quiet)
    }
}

/// MirroredParentSnooze is the snooze an attached session inherits from its parent on its origin, and whether that
/// parent's episode shows it.
public struct MirroredParentSnooze: Equatable, Sendable {
    public var snooze: SessionSnooze?
    public var showing: Bool
}

extension SessionSnapshot {
    /// restoredParentSnooze is the saved inheritance an origin reported, empty when it reported none; nil when none was
    /// reported, so a parent here governs again.
    var restoredParentSnooze: MirroredParentSnooze? {
        guard snoozeParentReported == true else { return nil }
        let snooze = snoozeParentUntil.flatMap { until in
            until.isFinite ? SessionSnooze(until: Date(timeIntervalSince1970: until),
                                           mode: snoozeParentMode.flatMap(SnoozeWakeMode.init(rawValue:)) ?? .quiet) : nil
        }
        return MirroredParentSnooze(snooze: snooze, showing: false)
    }

    var restoredSnooze: SessionSnooze? {
        guard let snoozedUntil, snoozedUntil.isFinite else { return nil }
        return SessionSnooze(until: Date(timeIntervalSince1970: snoozedUntil),
                             mode: snoozeMode.flatMap(SnoozeWakeMode.init(rawValue:)) ?? .quiet)
    }
}
