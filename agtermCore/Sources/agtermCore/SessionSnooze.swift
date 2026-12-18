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

    /// title is how a Wake Mode menu names the mode.
    public var title: String {
        switch self {
        case .quiet: "Quiet"
        case .whileBlocked: "Show While Blocked"
        case .onBlocked: "Wake When Blocked"
        }
    }

    /// summary is how a snoozed row's subtitle states the mode.
    public var summary: String {
        switch self {
        case .quiet: "quiet"
        case .whileBlocked: "shows while blocked"
        case .onBlocked: "wakes when blocked"
        }
    }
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

    /// presetTitle is how a menu names a preset: "1 Hour", "2 Days".
    public static func presetTitle(_ name: String) -> String {
        guard let count = Int(name.dropLast()), let unit = name.last else { return name }
        let word = switch unit {
        case "h": "Hour"
        case "d": "Day"
        default: "Week"
        }
        return "\(count) \(word)\(count == 1 ? "" : "s")"
    }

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

/// SnoozeReturnTime is a return time as the snoozed lists show it: a duration within the next twelve hours ("52 min",
/// "3 h"), else a clock time with the day when it is not today ("21:00", "tomorrow 9:00", "Thu 9:00", "Dec 24").
public struct SnoozeReturnTime: Equatable, Sendable {
    public let text: String
    public let isDuration: Bool

    /// inText is the popover's form: "in 52 min", "Thu 9:00".
    public var inText: String { isDuration ? "in \(text)" : text }
    /// backText is the palette subtitle's form: "back in 52 min", "Thu 9:00".
    public var backText: String { isDuration ? "back in \(text)" : text }

    public init(_ until: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) {
        let seconds = until.timeIntervalSince(now)
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 {
            (text, isDuration) = ("\(minutes) min", true)
            return
        }
        if seconds < 12 * 3600 {
            (text, isDuration) = ("\(Int((seconds / 3600).rounded())) h", true)
            return
        }
        isDuration = false
        let style = Date.FormatStyle(locale: locale, calendar: calendar)
        let time = until.formatted(style.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: until)).day ?? 0
        switch days {
        case ...0: text = time
        case 1: text = "tomorrow \(time)"
        case 2..<7: text = "\(until.formatted(style.weekday(.abbreviated))) \(time)"
        default: text = until.formatted(style.month(.abbreviated).day())
        }
    }
}
