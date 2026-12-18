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

    /// unsnoozeTitle names the Unsnooze action, which also wakes the parent when the parent hides the row.
    public static func unsnoozeTitle(wakesParent: Bool) -> String { wakesParent ? "Unsnooze with Parent" : "Unsnooze" }

    /// snoozeForTitle and wakeModeTitle name the parent's snooze, which they edit when the row has none of its own.
    public static func snoozeForTitle(editsParent: Bool) -> String { editsParent ? "Snooze Parent for" : "Snooze for" }

    public static func wakeModeTitle(editsParent: Bool) -> String { editsParent ? "Parent's Wake Mode" : "Wake Mode" }

    /// preset is a CLI preset's duration, nil for any other name.
    public static func preset(_ name: String) -> TimeInterval? {
        presets.first { $0.name == name }?.seconds
    }
}

/// SnoozeVisibility is the snooze rule over one window's sessions at one instant, shared by the Mac's sidebar and the
/// phone's list: which sessions are snoozed, which are hidden, and which have their alerts held.
public struct SnoozeVisibility: Sendable {
    /// Entry is a session's own snooze state and its parent.
    struct Entry: Sendable {
        let id: UUID
        let parent: UUID?
        /// snooze is the session's own snooze, expired or not.
        let snooze: SessionSnooze?
        let showing: Bool
        /// pinned keeps a snoozed session shown like a showing one: the Mac's selected session something other than the user
        /// hid, until the user leaves it.
        var pinned = false
    }

    /// hidden is every session the list leaves out. A parent shown as context for a companion visible on its own stays
    /// in, and never brings its other companions with it.
    public let hidden: Set<UUID>
    private let entries: [UUID: Entry]
    private let now: Date

    init(_ entries: [Entry], now: Date) {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.entries = byID
        self.now = now
        var hidden = Set<UUID>()
        var context = Set<UUID>()
        for entry in entries {
            let parent = entry.parent.flatMap { byID[$0] }
            let inherited = parent.flatMap { Self.active($0, now: now) }
            guard Self.active(entry, now: now) != nil || inherited != nil else { continue }
            if entry.showing || entry.pinned {
                if let parent, inherited != nil { context.insert(parent.id) }
                continue
            }
            if Self.active(entry, now: now) == nil, parent?.showing == true { continue }
            hidden.insert(entry.id)
        }
        self.hidden = hidden.subtracting(context)
    }

    /// init reads every session of `snapshot`, a catalog being one window's sessions.
    public init(_ snapshot: CatalogSnapshot, now: Date) {
        self.init(snapshot.workspaces.flatMap(\.sessions).map { session in
            Entry(id: session.id, parent: session.fields.parent, snooze: session.fields.snooze?.snooze,
                  showing: session.fields.snooze?.showing ?? false)
        }, now: now)
    }

    public func isSnoozed(_ id: UUID) -> Bool { own(id) != nil || parentSnooze(of: id) != nil }

    /// holdsDelivery says the session's alerts and attention are held: snoozed, and its own episode not showing.
    public func holdsDelivery(_ id: UUID) -> Bool { isSnoozed(id) && entries[id]?.showing != true }

    /// returns is when the session comes back: the later of its own and its parent's return time.
    public func returns(_ id: UUID) -> Date? { [own(id)?.until, parentSnooze(of: id)?.until].compactMap(\.self).max() }

    /// mode is the mode governing the session: its own snooze's, else its parent's.
    public func mode(_ id: UUID) -> SnoozeWakeMode? { (own(id) ?? parentSnooze(of: id))?.mode }

    /// owner is the session whose snooze Snooze for and Wake Mode change: its own, else the snoozed parent's.
    public func owner(_ id: UUID) -> UUID? {
        if own(id) != nil { return id }
        return parentSnooze(of: id) != nil ? entries[id]?.parent : nil
    }

    /// wakesParent says an unsnooze of the session also ends its parent's snooze.
    public func wakesParent(_ id: UUID) -> Bool { parentSnooze(of: id) != nil }

    private func own(_ id: UUID) -> SessionSnooze? { entries[id].flatMap { Self.active($0, now: now) } }

    private func parentSnooze(of id: UUID) -> SessionSnooze? { entries[id]?.parent.flatMap(own) }

    private static func active(_ entry: Entry, now: Date) -> SessionSnooze? {
        guard let snooze = entry.snooze, snooze.until > now else { return nil }
        return snooze
    }
}

/// SnoozeWire is a session's snooze as a host's catalog publishes it to the phone and as a remote window saves it:
/// its own return time and mode, and whether its episode shows it. A session with no snooze of its own still carries
/// one, since a companion its parent's snooze hides can be showing.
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
    init(of session: Session) {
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
        let minutes = max(1, (seconds / 60).rounded(.up))
        if minutes < 60 {
            (text, isDuration) = ("\(Int(minutes)) min", true)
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
