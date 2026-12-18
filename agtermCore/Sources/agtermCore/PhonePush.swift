import Foundation

/// PhonePushBook is the host's `phone-push.json`: each paired phone's relay registration, keyed by the phone's public
/// key. A registration lets its holder push to that phone, so the file is the user's alone (0600), replaced by rename
/// under a lock file every writer shares.
public struct PhonePushBook: Sendable {
    /// registrationLimit bounds a registration's length; the relay's sealed grants are far shorter.
    static let registrationLimit = 2048

    public enum Failure: Error, Equatable {
        case malformedRegistration
        case unknownPhone
        case io(String)

        public var message: String {
            switch self {
            case .malformedRegistration: "the registration is not a relay registration"
            case .unknownPhone: "no paired phone has this key"
            case .io(let text): text
            }
        }
    }

    public let file: URL

    public init(file: URL) { self.file = file }

    /// init(stateDirectory:) is the book of the agterm state directory `stateDirectory`.
    public init(stateDirectory: String) {
        file = URL(fileURLWithPath: stateDirectory).appendingPathComponent("phone-push.json")
    }

    /// standard is the book in the agterm state directory, the one `agtermctl` and both hosts resolve alike.
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> PhonePushBook {
        PhonePushBook(stateDirectory: environment[DebugStateDirectory.environmentKey].flatMap { $0.isEmpty ? nil : $0 }
            ?? ControlResolve.defaultStateDirectory(environment: environment))
    }

    /// entries maps a phone key's base64 to its registration; empty when the file does not exist.
    public func entries() throws -> [String: String] {
        guard let data = try? Data(contentsOf: file) else {
            if FileManager.default.fileExists(atPath: file.path) { throw Failure.io("cannot read \(file.path)") }
            return [:]
        }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// set files `registration` for `key`, refusing a key that is not one of `phones`.
    public func set(_ registration: String, for key: PhoneKey, phones: AuthorizedPhones) throws {
        guard Self.isRegistration(registration) else { throw Failure.malformedRegistration }
        try update { entries in
            guard try Self.managed(phones).contains(key.base64) else { throw Failure.unknownPhone }
            entries[key.base64] = registration
        }
    }

    /// clear drops `key`'s registration; with `sent` only while it still holds that one, so a late refusal of an old
    /// registration keeps a newer one.
    public func clear(_ key: String, sent: String? = nil) throws {
        try update { entries in
            if let sent, entries[key] != sent { return }
            entries[key] = nil
        }
    }

    /// reconciled drops the registrations of keys no longer paired and returns the rest. Membership is read under the
    /// book's lock, so a phone enrolled meanwhile is never judged on a stale list.
    public func reconciled(phones: AuthorizedPhones) throws -> [String: String] {
        var kept: [String: String] = [:]
        try update { entries in
            let managed = try Self.managed(phones)
            entries = entries.filter { managed.contains($0.key) }
            kept = entries
        }
        return kept
    }

    static func isRegistration(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= registrationLimit
            && text.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_" }
    }

    private static func managed(_ phones: AuthorizedPhones) throws -> Set<String> {
        do {
            return Set(try phones.keys().values.map(\.base64))
        } catch let failure as AuthorizedPhones.Failure {
            throw Failure.io(failure.message)
        }
    }

    private func update(_ change: (inout [String: String]) throws -> Void) throws {
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lockPath = file.path + ".lock"
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.io("cannot open \(lockPath)") }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Failure.io("cannot lock \(lockPath)") }
        }
        defer { flock(fd, LOCK_UN) }
        var entries = try self.entries()
        let before = entries
        try change(&entries)
        guard entries != before else { return }
        let data = try JSONEncoder().encode(entries)
        let temporary = dir.appendingPathComponent(".phone-push.\(UUID().uuidString).json")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Failure.io("cannot write \(temporary.path)")
        }
        guard rename(temporary.path, file.path) == 0 else {
            unlink(temporary.path)
            throw Failure.io("cannot replace \(file.path)")
        }
    }
}

/// PhonePush sends the paired phones one alert per waiting episode of a session: from its first held question or first
/// turn into `blocked` until it has no hold and is not blocked. Only this host's own statuses and holds reach it. While
/// a Mac is in use the alert waits, and goes out once none is, if the episode still runs. Within `repeatQuiet` of a
/// session's last alert only a new held question alerts it again.
@MainActor
public final class PhonePush {
    /// Target is the pane an alert points the phone at, built by the store while the session is live and no phone has
    /// the pane open.
    public struct Target: Equatable, Sendable {
        public let session: UUID
        public let pane: UUID
        public let sessionName: String
        /// question is the hold the phone list shows for the session, when it has one.
        public let question: String?
        public let expires: Date?
    }

    /// Alert is the relay's `/push` request for one registration.
    public struct Alert: Encodable, Equatable, Sendable {
        public let registration: String
        public let hostName: String
        public let sessionName: String
        public let window: String
        public let session: String
        public let pane: String
        public let question: String?
        public let expiresIn: Int
    }

    /// Answer is the relay's verdict on one alert; `unregistered` means the phone will never take this registration again.
    public enum Answer: Equatable, Sendable {
        case sent
        case unregistered
        case failed
    }

    public typealias Sender = @Sendable (Alert) async -> Answer

    /// blockedLife is how long an alert for a blocked session stays deliverable, in seconds.
    static let blockedLife = 600
    /// repeatQuiet is how long after an alert a session's next episode stays unannounced unless it holds a new
    /// question: a replacing notification still sounds the phone.
    static let repeatQuiet: TimeInterval = 600
    /// nameLimit is the relay's cap on a name, in UTF-16 units.
    static let nameLimit = 64
    /// inFlightLimit bounds alerts being sent; an episode arriving past it goes unannounced, one held back waits.
    static let inFlightLimit = 8
    /// awayCheck is how often episodes waiting for the user to leave every Mac look again.
    static let awayCheck: Duration = .seconds(5)

    private struct Episode {
        var blocked: Bool
        let generation: Int
        /// muted is an episode `repeatQuiet` silenced; a hold arriving during it tries again.
        var muted = false
        /// waitsForAway rebuilds the target of an alert held back while a Mac was in use.
        var waitsForAway: (@MainActor () -> Target?)?
    }

    private var episodes: [UUID: Episode] = [:]
    /// lastAlerts is each session's latest alert the relay accepted; sending holds the alerts still in flight by send.
    private var lastAlerts: [UUID: (at: Date, question: String?)] = [:]
    private var sending: [Int: (session: UUID, question: String?)] = [:]
    private var sends = 0
    private var generation = 0
    private var inFlight = 0
    private var awayWatch: Task<Void, Never>?
    private let book: PhonePushBook
    private let phones: AuthorizedPhones
    private let hostName: String
    private let send: Sender
    private let now: () -> Date
    /// held is the host's held-question book; an episode lasts while it holds a question for the session.
    public weak var held: HeldQuestions? {
        didSet { held?.onEnded = { [weak self] hold in self?.endIfIdle(hold.session) } }
    }
    /// windowOf is the window holding a session; an alert for a session in none is dropped.
    public var windowOf: (UUID) -> UUID? = { _ in nil }
    /// paneQuiet is the host's check that nobody views a session's pane; a host whose check waits on I/O does that
    /// off the main actor.
    public var paneQuiet: @MainActor (UUID, UUID) async -> Bool = { _, _ in false }
    /// away is the host's check that no Mac is in use: neither this one, when it is a Mac, nor one viewing its sessions.
    public var away: @MainActor () -> Bool = { true }
    /// pause waits between away checks; tests replace it.
    var pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    /// settled runs after each alert attempt is sent or dropped, never for one waiting on `away`; tests wait on it.
    var settled: (() -> Void)?

    public init(book: PhonePushBook, phones: AuthorizedPhones, hostName: String, now: @escaping () -> Date = Date.init,
                send: @escaping Sender) {
        self.book = book
        self.phones = phones
        self.hostName = Self.clipped(hostName)
        self.send = send
        self.now = now
    }

    /// waiting is a hold or a `blocked` status in `session`. The first of an episode, or a hold in a muted one, alerts the
    /// phones when no Mac is in use, `target` builds one both before and after the host's `paneQuiet`, for the same pane,
    /// the episode is still the same, and it repeats no recent alert (`repeatQuiet`). An episode arriving past
    /// `inFlightLimit` goes unannounced, so a burst starts no unbounded view checks.
    /// A `held` session (its snooze holds delivery) keeps its episode but attempts nothing, so an unsnooze replays no
    /// alert for it.
    func waiting(_ session: UUID, blocked: Bool, held: Bool = false, target: @escaping @MainActor () -> Target?) {
        if var episode = episodes[session] {
            episode.blocked = episode.blocked || blocked
            let retry = episode.muted && !blocked && !held
            if retry { episode.muted = false }
            episodes[session] = episode
            if retry { attempt(session, target: target) }
            return
        }
        generation += 1
        episodes[session] = Episode(blocked: blocked, generation: generation)
        if !held { attempt(session, target: target) }
    }

    /// suppress drops `session`'s alert that waits for the user to leave every Mac, and one still checking its pane,
    /// keeping the episode: its delivery became held, and an unsnooze must not send it late.
    func suppress(_ session: UUID) {
        guard let episode = episodes[session] else { return }
        generation += 1
        episodes[session] = Episode(blocked: episode.blocked, generation: generation, muted: episode.muted)
    }

    private func attempt(_ session: UUID, target: @escaping @MainActor () -> Target?) {
        guard let episode = episodes[session]?.generation else { return }
        guard away() else { return waitForAway(session, target: target) }
        guard inFlight < Self.inFlightLimit else { return }
        inFlight += 1
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let first = target() else { return release() }
            let quiet = await paneQuiet(session, first.pane)
            guard episodes[session]?.generation == episode, let current = target(), current.pane == first.pane,
                  let window = windowOf(session) else { return release() }
            guard away() else {
                inFlight -= 1
                return waitForAway(session, target: target)
            }
            guard quiet else { return release() }
            guard !repeats(current) else {
                episodes[session]?.muted = true
                return release()
            }
            announce(current, window: window)
        }
    }

    /// waitForAway holds `session`'s alert until no Mac is in use, checking every `awayCheck` while any alert waits.
    private func waitForAway(_ session: UUID, target: @escaping @MainActor () -> Target?) {
        episodes[session]?.waitsForAway = target
        guard awayWatch == nil else { return }
        awayWatch = Task { @MainActor [weak self] in
            while let pause = self?.pause {
                await pause(Self.awayCheck)
                guard let self, !Task.isCancelled else { return }
                let waiting = episodes.compactMap { id, episode in episode.waitsForAway.map { (id, episode.generation, $0) } }
                if waiting.isEmpty {
                    awayWatch = nil
                    return
                }
                guard away() else { continue }
                for (id, _, target) in waiting.sorted(by: { $0.1 < $1.1 }) {
                    guard inFlight < Self.inFlightLimit else { break }
                    episodes[id]?.waitsForAway = nil
                    attempt(id, target: target)
                }
            }
        }
    }

    /// unblocked is the session's status leaving `blocked`; the episode ends unless a hold remains.
    func unblocked(_ session: UUID) {
        guard episodes[session] != nil else { return }
        episodes[session]?.blocked = false
        endIfIdle(session)
    }

    /// forget ends `session`'s episode as it leaves the store, so its next wait after an undo alerts again.
    func forget(_ session: UUID) {
        episodes[session] = nil
        lastAlerts[session] = nil
        sending = sending.filter { $0.value.session != session }
    }

    private func repeats(_ target: Target) -> Bool {
        let covers = { (question: String?) in target.question == nil || target.question == question }
        if sending.values.contains(where: { $0.session == target.session && covers($0.question) }) { return true }
        guard let last = lastAlerts[target.session], now().timeIntervalSince(last.at) < Self.repeatQuiet else { return false }
        return covers(last.question)
    }

    private func record(_ session: UUID, send id: Int, at: Date, question: String?, sent: Bool) {
        guard sending.removeValue(forKey: id) != nil, sent, lastAlerts[session].map({ $0.at <= at }) ?? true else { return }
        lastAlerts = lastAlerts.filter { at.timeIntervalSince($0.value.at) < Self.repeatQuiet }
        lastAlerts[session] = (at, question)
    }

    private func endIfIdle(_ session: UUID) {
        guard episodes[session]?.blocked == false, held?.held.contains(where: { $0.session == session }) != true else { return }
        episodes[session] = nil
    }

    private func announce(_ target: Target, window: UUID) {
        let at = now()
        sends += 1
        let id = sends
        sending[id] = (target.session, target.question)
        let expiresIn = target.expires.map { Int($0.timeIntervalSince(now()).rounded(.down)) } ?? Self.blockedLife
        let template = Alert(registration: "", hostName: hostName, sessionName: Self.clipped(target.sessionName),
                             window: window.uuidString.lowercased(), session: target.session.uuidString.lowercased(),
                             pane: target.pane.uuidString.lowercased(), question: target.question,
                             expiresIn: min(max(expiresIn, 1), 3600))
        let (book, phones, send) = (book, phones, send)
        Task.detached {
            let sent = await Self.deliver(template, book: book, phones: phones, send: send)
            await MainActor.run { [weak self] in
                guard let self else { return }
                record(target.session, send: id, at: at, question: target.question, sent: sent)
                release()
            }
        }
    }

    private func release() {
        inFlight -= 1
        settled?()
    }

    /// deliver reports whether the relay accepted the alert for any phone.
    private nonisolated static func deliver(_ template: Alert, book: PhonePushBook, phones: AuthorizedPhones,
                                            send: Sender) async -> Bool {
        guard let first = try? book.reconciled(phones: phones) else { return false }
        var sent = false
        for key in first.keys.sorted() {
            // a phone removed or re-enrolled while an earlier send waited gets the book's current word
            guard let registration = try? book.reconciled(phones: phones)[key] else { continue }
            let alert = Alert(registration: registration, hostName: template.hostName, sessionName: template.sessionName,
                              window: template.window, session: template.session, pane: template.pane,
                              question: template.question, expiresIn: template.expiresIn)
            switch await send(alert) {
            case .sent: sent = true
            case .unregistered: try? book.clear(key, sent: registration)
            case .failed: break
            }
        }
        return sent
    }

    /// clipped makes `name` fit the relay: control characters become spaces and it ends at a character boundary within
    /// `nameLimit` UTF-16 units; an empty name becomes "agterm".
    static func clipped(_ name: String) -> String {
        var out = ""
        for character in name {
            let clean = character.unicodeScalars.contains { $0.properties.generalCategory == .control } ? " " : String(character)
            guard out.utf16.count + clean.utf16.count <= nameLimit else { break }
            out += clean
        }
        let trimmed = out.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "agterm" : trimmed
    }
}
