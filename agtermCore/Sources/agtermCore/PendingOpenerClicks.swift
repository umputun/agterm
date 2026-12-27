import Foundation

/// PendingOpenerClicks holds the clicks this Mac forwarded asking for a snapshot, each scoped to the presentation
/// connection and session it was made in and carrying the `open` rules of click time, so a keymap reload
/// during the transfer cannot change which command runs. An entry stays, in flight, from an accepted snapshot until
/// the spawn or a failure retires it; one whose origin opened a page instead is never answered and expires. A click
/// that saves its file is booked here too, with no rules, and never expires unreported: `overdue` lists it.
@MainActor
public final class PendingOpenerClicks {
    /// window bounds how long a click waits for its snapshot, the origin's own claim window.
    public static let window = AppStore.pageClaimWindow
    /// readDeadline bounds an accepted snapshot's transfer, the largest page's file over a slow link included.
    public static let readDeadline: TimeInterval = 120

    public struct Entry: Equatable, Sendable {
        public let click: UUID
        public let connection: UUID
        public let session: UUID
        public let candidates: [LinkPolicy.LinkLocation]
        public let rules: [FileOpener]
        /// saves marks a click whose file goes to a place the user picks instead of to a rule.
        public let saves: Bool
        let created: Date
        fileprivate var accepted: Date?
        /// line is the one the click gave the accepted snapshot's name.
        public fileprivate(set) var line: Int?
        public var inFlight: Bool { accepted != nil }
    }

    private var entries: [UUID: Entry] = [:]
    private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// contains says whether `click` is still booked, for state a caller keeps beside the book.
    public func contains(_ click: UUID) -> Bool { entries[click] != nil }

    /// record books a click on `raw` when one of `rules` takes a name it may resolve to, and returns its id; nil when
    /// none could, which sends the click as before.
    public func record(raw: String, connection: UUID, session: UUID, rules: [FileOpener]) -> UUID? {
        expire()
        let candidates = LinkPolicy.candidateNames(for: raw)
        let eligible = rules.filter { rule in candidates.contains { rules.opener(forFile: $0.path) == rule } }
        guard !eligible.isEmpty else { return nil }
        let click = UUID()
        entries[click] = Entry(click: click, connection: connection, session: session, candidates: candidates,
                               rules: eligible, saves: false, created: now())
        return click
    }

    /// recordSave books a click on `raw` whose file is to be saved, and returns its id; nil when `raw` names no file.
    public func recordSave(raw: String, connection: UUID, session: UUID) -> UUID? {
        let candidates = LinkPolicy.candidateNames(for: raw)
        guard !candidates.isEmpty else { return nil }
        let click = UUID()
        entries[click] = Entry(click: click, connection: connection, session: session, candidates: candidates,
                               rules: [], saves: true, created: now())
        return click
    }

    /// selectors are the selector texts of a booked click's rules that take one of its candidate names.
    public func selectors(for click: UUID) -> [String] {
        guard let entry = entries[click] else { return [] }
        var texts: [String] = []
        for selector in entry.rules.flatMap(\.selectors) where entry.candidates.contains(where: { selector.matches($0.path) }) {
            if !texts.contains(selector.text) { texts.append(selector.text) }
        }
        return texts
    }

    /// accept takes the one snapshot a booked click may get: from its own connection and session, within the window,
    /// for one of its candidate names within `LinkPolicy.snapshotBytes`, and only once. It returns the entry, now in
    /// flight, and the rule the name picks.
    public func accept(_ snapshot: PresentationLinkSnapshot, connection: UUID,
                       session: UUID) -> (entry: Entry, rule: FileOpener)? {
        expire()
        guard snapshot.isAcceptable, let rule = entries[snapshot.click]?.rules.opener(forFile: snapshot.name),
              let entry = admit(snapshot, connection: connection, session: session) else { return nil }
        return (entry, rule)
    }

    /// acceptSave takes the one snapshot a click booked to save may get, on `accept`'s terms with
    /// `LinkPolicy.saveBytes` as the limit. It returns the entry, now in flight.
    public func acceptSave(_ snapshot: PresentationLinkSnapshot, connection: UUID, session: UUID) -> Entry? {
        guard snapshot.isAcceptable(maxBytes: LinkPolicy.saveBytes), let booked = entries[snapshot.click], booked.saves,
              !isUnanswered(booked) else { return nil }
        return admit(snapshot, connection: connection, session: session)
    }

    private func admit(_ snapshot: PresentationLinkSnapshot, connection: UUID, session: UUID) -> Entry? {
        guard var entry = entries[snapshot.click], !entry.inFlight, entry.connection == connection, entry.session == session,
              let candidate = entry.candidates.first(where: { $0.path == snapshot.name }) else { return nil }
        entry.accepted = now()
        entry.line = candidate.line
        entries[snapshot.click] = entry
        return entry
    }

    /// retire removes a click for its spawn, a failure or a refusal naming it.
    @discardableResult
    public func retire(_ click: UUID) -> Entry? {
        entries.removeValue(forKey: click)
    }

    /// teardown removes every click of a connection that ended; the caller cancels the in-flight ones' transfers.
    public func teardown(connection: UUID) -> [Entry] {
        let gone = entries.values.filter { $0.connection == connection }
        for entry in gone { entries[entry.click] = nil }
        return gone
    }

    /// expire drops the clicks no snapshot reached within the window, except a save, whose user waits for a word.
    public func expire() {
        entries = entries.filter { $0.value.saves || !isUnanswered($0.value) }
    }

    /// overdue lists the in-flight clicks whose transfer outlived `readDeadline` and the saves no snapshot reached within
    /// the window; the caller retires and fails them.
    public func overdue() -> [Entry] {
        let cutoff = now().addingTimeInterval(-Self.readDeadline)
        return entries.values.filter { entry in
            entry.accepted.map { $0 < cutoff } ?? (entry.saves && isUnanswered(entry))
        }
    }

    private func isUnanswered(_ entry: Entry) -> Bool {
        !entry.inFlight && entry.created < now().addingTimeInterval(-Self.window)
    }
}
