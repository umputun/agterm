import Foundation
import Observation

/// ReviewPlace is where a review shows, kept so it comes back there after a restart or a closed window.
public struct ReviewPlace: Codable, Equatable, Sendable {
    public internal(set) var session: UUID
    /// pane is the identity of the pane the review covers, nil for the whole session.
    public internal(set) var pane: UUID?
    /// window is the window the review is in, nil on a host without windows.
    public internal(set) var window: UUID?
    public var sizePercent: Int?
    public var points = OverlayPointSize()
    public var fit: Bool
    public var hidden: Bool

    public init(session: UUID, pane: UUID?, window: UUID? = nil, sizePercent: Int? = nil, fit: Bool = false, hidden: Bool = false) {
        self.session = session
        self.pane = pane
        self.window = window
        self.sizePercent = sizePercent
        self.fit = fit
        self.hidden = hidden
    }

    /// resize saves a size given to the panel, over the one it opened with.
    mutating func resize(_ percent: Int?, _ points: OverlayPointSize) {
        sizePercent = percent
        self.points = points
        fit = false
    }
}

/// ReviewFailure is why a review command or edit was refused.
public enum ReviewFailure: Error, Codable, Equatable, Sendable {
    case unknown
    case ended(ReviewOutcome)
    /// stale is an edit made against an older draft; it carries the current revision.
    case stale(Int)
    case refused(String)
    /// open lists the questions that hold back a submit.
    case open([String])
    /// notSaved is a write the disk refused; the registry keeps the change in memory.
    case notSaved(String)

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .unknown: return "no such review"
        case .ended(let outcome): return "the review was already \(outcome.rawValue)"
        case .stale: return "the review changed meanwhile"
        case .refused(let reason): return reason
        case .open(let cards):
            return "\(cards.joined(separator: ", ")) not answered: answer \(cards.count == 1 ? "it" : "them"), or leave a file note saying why not"
        case .notSaved(let reason): return "the review could not be saved: \(reason)"
        }
    }
}

/// ReviewEvent is one change of a review as the event stream reports it.
struct ReviewEvent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case opened, changed, later
        case ended(ReviewOutcome, ReviewRoute)
    }

    public let kind: Kind
    public let id: UUID
    public let title: String
    public let revision: Int
    public let place: ReviewPlace
}

/// ReviewRegistry holds every open review and the newest answers, and is the only writer of both. A change is on disk
/// before it is reported saved.
@MainActor
@Observable
public final class ReviewRegistry {
    public static let shared = ReviewRegistry()
    static let retainedAnswers = 32

    /// Entry is an open review with what the user made of it so far.
    public struct Entry: Sendable {
        public let review: Review
        public internal(set) var place: ReviewPlace
        public internal(set) var draft: ReviewDraft
        /// files are the copies of a folder review, one for each file with a card or a note.
        var files: [ReviewFile]?
        /// unsaved says the last change is only in memory.
        public internal(set) var unsaved = false
        public let openedAt: Date
        /// later is when the user put the review aside, nil when he did not.
        public internal(set) var later: Date?
        /// visit is where a review shown over another session is, kept in memory only, so a restart brings it home.
        var visit: ReviewPlace?
        /// shownAt is where the review shows, or waits to.
        public var shownAt: ReviewPlace { visit ?? place }
    }

    public private(set) var open: [UUID: Entry] = [:]
    @ObservationIgnored private var answers: [ReviewAnswer] = []
    @ObservationIgnored private var loaded: [UUID: ReviewSource] = [:]
    /// directory is `<state>/reviews`, nil to keep reviews in memory only.
    @ObservationIgnored public private(set) var directory: URL?
    /// onEvent is told every open, change and end.
    @ObservationIgnored var onEvent: ((ReviewEvent) -> Void)?
    /// onReady is told the place of a review that can go to another screen now, or back into its slot.
    @ObservationIgnored var onReady: ((ReviewPlace) -> Void)?
    @ObservationIgnored let screens = ReviewScreens()

    public init(directory: URL? = nil) { self.directory = directory }

    // MARK: Reading

    public func entry(_ id: UUID) -> Entry? { open[id] }

    func version(_ id: UUID) -> ReviewVersion? { open[id].map { ReviewVersion(revision: $0.draft.revision, unsaved: $0.unsaved) } }

    public func answer(_ id: UUID) -> ReviewAnswer? { answers.last { $0.id == id } }

    /// reviews are the open reviews `matching` accepts, oldest first.
    public func reviews(where matching: (ReviewPlace) -> Bool) -> [Entry] {
        open.values.filter { matching($0.place) }.sorted { ($0.openedAt, $0.review.id.uuidString) < ($1.openedAt, $1.review.id.uuidString) }
    }

    /// visitors are the open reviews of other sessions shown over session `id`, oldest first.
    func visitors(of id: UUID) -> [UUID] { reviews { _ in true }.filter { $0.visit?.session == id }.map(\.review.id) }

    /// resolve finds the review `text` names, here or among `others`, by id or by a prefix only one review has.
    public func resolve(_ text: String, among others: Set<UUID> = []) -> UUID? {
        let ids = Set(open.keys).union(answers.map(\.id)).union(others)
        if let id = UUID(uuidString: text) { return ids.contains(id) ? id : nil }
        guard !text.isEmpty else { return nil }
        let matches = ids.filter { $0.uuidString.hasPrefix(text.uppercased()) }
        return matches.count == 1 ? matches.first : nil
    }

    /// source is what review `id` shows, read from disk on first use after a restart; nil when it cannot be read.
    public func source(_ id: UUID) -> ReviewSource? {
        if let source = loaded[id] { return source }
        guard let entry = open[id], let folder = folder(id) else { return nil }
        let data = entry.review.kind == .folder ? Data() : try? Data(contentsOf: folder.appendingPathComponent(Self.sourceFile))
        guard let data else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        let stored = (try? Data(contentsOf: folder.appendingPathComponent(Self.picturesFile)))
            .flatMap { try? JSONDecoder().decode(StoredPictures.self, from: $0) }
        let content = entry.review.kind == .folder ? .folder(ReviewFiles(directory: ReviewFiles.directory(of: id, in: directory), copies: entry.files ?? []))
            : ReviewSource.content(text, of: entry.review)
        let source = ReviewSource(review: entry.review, text: text, content: content,
                                  pictures: ReviewPictures(document: stored?.document ?? [:], cards: stored?.cards ?? [:]), fit: entry.place.fit)
        loaded[id] = source
        return source
    }

    // MARK: Changing

    /// create saves `source` as an open review; nothing is kept when the disk refuses it.
    func create(_ source: ReviewSource, place: ReviewPlace, at date: Date = Date()) throws {
        let id = source.review.id
        let entry = Entry(review: source.review, place: place, draft: ReviewDraft(for: source.review), files: source.files?.copies, openedAt: date)
        if let folder = folder(id) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try write(Data(source.text.utf8), to: Self.sourceFile, of: id)
                if source.pictures != ReviewPictures() {
                    let stored = StoredPictures(document: source.pictures.document, cards: source.pictures.cards)
                    try write(JSONEncoder().encode(stored), to: Self.picturesFile, of: id)
                }
                // last, since a folder without it is an open that never finished
                try saveEntry(entry)
            } catch {
                source.files?.end()
                try? FileManager.default.removeItem(at: folder)
                throw ReviewFailure.notSaved(error.localizedDescription)
            }
        }
        source.files?.save()
        open[id] = entry
        loaded[id] = source
    }

    /// discard forgets a review that found no place to show, as if it never opened.
    func discard(_ id: UUID) {
        open[id] = nil
        loaded.removeValue(forKey: id)?.files?.end()
        forgetScreens(of: id)
        if let folder = folder(id) { try? FileManager.default.removeItem(at: folder) }
    }

    /// apply makes one change to the draft of review `id` and returns its revision. `revision` is the draft the change was
    /// made against, nil to apply it to the current one. A change the disk refuses stays in the draft, and applying it
    /// again saves it. `version` is the one of the file a folder's note was made on, which becomes its copy.
    @discardableResult
    public func apply(_ edit: ReviewEdit, to id: UUID, revision: Int? = nil, version: Int? = nil) -> Result<Int, ReviewFailure> {
        guard let version, case .note(let anchor, _) = edit, let path = anchor.path, let files = open[id].flatMap({ _ in source(id)?.files }) else {
            return apply([edit], to: id, revision: revision)
        }
        if let revision, let now = open[id]?.draft.revision, now != revision { return .failure(.stale(now)) }
        // one that takes away a note which is not there leaves the file as it is, and never takes one made on another version
        if edit.isBlankNote, open[id]?.draft.note(at: anchor) == nil { return apply([edit], to: id, revision: revision) }
        if let refusal = files.adopt(version, of: path) { return .failure(.refused(refusal)) }
        let result = apply([edit], to: id, revision: revision)
        // a refused or blank note leaves the file without one
        if let entry = open[id] { files.refer(to: entry.draft.paths(in: entry.review)) }
        return result
    }

    /// note writes a command's note. In a folder it goes on the file's copy, else on the version an editor is open on, else on
    /// the file as it is now.
    func note(_ anchor: ReviewAnchor, _ text: String, in id: UUID) async -> Result<Int, ReviewFailure> {
        guard let entry = open[id], entry.review.kind == .folder, let files = source(id)?.files, let path = anchor.path else {
            return apply(.note(anchor, text), to: id)
        }
        let edit = ReviewEdit.note(ReviewAnchor(path: path, side: anchor.side == .new ? nil : anchor.side, lines: anchor.lines), text)
        // with no copy there is no note a blank one could take away
        if files.copy(path) != nil || edit.isBlankNote { return apply(edit, to: id) }
        if let version = files.edited(path) { return apply(edit, to: id, version: version) }
        let reader = UUID(), root = entry.review.path
        defer { files.finish(reader) }
        switch await Task.detached(operation: { files.noted(path, from: root, by: reader) }).value {
        case .failure(let error): return .failure(.refused(error.message))
        // one adopted, or an editor opened, while the file was read comes first
        case .success(let read): return apply(edit, to: id, version: files.copy(path)?.version ?? files.edited(path) ?? read.version)
        }
    }

    /// apply makes all `edits` as one change, or none of them.
    func apply(_ edits: [ReviewEdit], to id: UUID, revision: Int?) -> Result<Int, ReviewFailure> {
        guard var entry = open[id] else { return .failure(missing(id)) }
        let before = entry.draft.revision
        switch edited(entry, by: edits, revision: revision) {
        case .success(let draft): entry.draft = draft
        case .failure(let failure): return .failure(failure)
        }
        let changed = entry.draft.revision != before
        guard changed || entry.unsaved else { return .success(before) }
        if let files = source(id)?.files {
            files.refer(to: entry.draft.paths(in: entry.review))
            entry.files = files.copies
        }
        open[id] = entry
        let failure = saveDraft(id)
        if changed { onEvent?(event(.changed, entry)) }
        if failure == nil { retryMove(id) }
        return failure.map(Result.failure) ?? .success(entry.draft.revision)
    }

    /// edited is the draft of `entry` with all `edits` made, checked and not stored.
    private func edited(_ entry: Entry, by edits: [ReviewEdit], revision: Int?) -> Result<ReviewDraft, ReviewFailure> {
        var draft = entry.draft
        if let revision, revision != draft.revision { return .failure(.stale(draft.revision)) }
        guard let source = source(entry.review.id) else { return .failure(.refused("the reviewed text cannot be read")) }
        for edit in edits {
            switch source.content.check(edit, review: entry.review) {
            case .success(let checked): _ = draft.apply(checked)
            case .failure(let error): return .failure(.refused(error.message))
            }
        }
        return .success(draft)
    }

    /// saveAgain tries a draft the disk refused once more, and says whether the draft is on the disk now.
    @discardableResult
    public func saveAgain(_ id: UUID) -> Bool {
        guard let entry = open[id] else { return false }
        return !entry.unsaved || saveDraft(id) == nil
    }

    private func saveDraft(_ id: UUID) -> ReviewFailure? {
        guard let entry = open[id] else { return missing(id) }
        do {
            try saveEntry(entry)
        } catch {
            open[id]?.unsaved = true
            return .notSaved(error.localizedDescription)
        }
        open[id]?.unsaved = false
        loaded[id]?.files?.save()
        if entry.unsaved { onReady?(entry.shownAt) }
        return nil
    }

    /// end closes review `id` with `outcome`. A submit takes `answers` with it and is refused while a question blocks it or
    /// its answer cannot be saved, which leaves the draft as it was; a cancel always ends the review.
    @discardableResult
    func end(_ id: UUID, _ outcome: ReviewOutcome, by route: ReviewRoute, with answers: ReviewAnswers? = nil, at date: Date = Date()) -> ReviewFailure? {
        guard var entry = open[id] else { return missing(id) }
        let content: ReviewContent
        if outcome == .submitted {
            if let answers {
                switch edited(entry, by: answers.edits, revision: answers.revision) {
                case .success(let draft): entry.draft = draft
                case .failure(let failure): return failure
                }
            }
            let blocking = entry.draft.blocking(in: entry.review)
            guard blocking.isEmpty else { return .open(blocking.map(\.id)) }
            guard let source = source(id) else { return .refused("the reviewed text cannot be read") }
            content = source.content
        } else {
            content = loaded[id]?.content ?? .document(lines: [], blocks: false)
        }
        let answer = ReviewAnswer(entry.review, draft: entry.draft, content: content, outcome: outcome, by: route, at: date)
        do {
            try saveAnswer(answer)
        } catch {
            if outcome == .submitted { return .notSaved(error.localizedDescription) }
            // without this the next launch would bring the cancelled review back
            if let folder = folder(id) { try? FileManager.default.removeItem(at: folder) }
        }
        open[id] = nil
        loaded.removeValue(forKey: id)?.files?.end()
        forgetScreens(of: id)
        HeldReviews.shared.forget(id)
        self.answers.append(answer)
        dropOldAnswers()
        onEvent?(event(.ended(outcome, route), entry))
        return nil
    }

    /// setPlace saves how review `id` is shown, for its return.
    func setPlace(of id: UUID, _ change: (inout ReviewPlace) -> Void) {
        guard var entry = open[id] else { return }
        change(&entry.place)
        guard entry.place != open[id]?.place else { return }
        open[id] = entry
        _ = saveDraft(id)
    }

    /// setPanel changes how the panel that shows review `id` looks, which is saved only for its own session.
    func setPanel(of id: UUID, _ change: (inout ReviewPlace) -> Void) {
        if open[id]?.visit == nil { return setPlace(of: id, change) }
        guard var visit = open[id]?.visit else { return }
        change(&visit)
        if visit != open[id]?.visit { open[id]?.visit = visit }
    }

    func setVisit(of id: UUID, _ visit: ReviewPlace?) { open[id]?.visit = visit }

    /// setLater puts review `id` aside at `date`, or takes that back; a disk that refuses it changes nothing.
    func setLater(of id: UUID, _ date: Date?) -> ReviewFailure? {
        guard var entry = open[id] else { return missing(id) }
        guard entry.later != date else { return nil }
        entry.later = date
        do {
            try saveEntry(entry)
        } catch {
            return .notSaved(error.localizedDescription)
        }
        // the draft went to the disk with it
        loaded[id]?.files?.save()
        let wasUnsaved = entry.unsaved
        entry.unsaved = false
        open[id] = entry
        if date != nil { onEvent?(event(.later, entry)) }
        if wasUnsaved { onReady?(entry.shownAt) }
        return nil
    }

    func announceOpened(_ id: UUID) {
        guard let entry = open[id] else { return }
        onEvent?(event(.opened, entry))
    }

    func missing(_ id: UUID) -> ReviewFailure { answer(id).map { .ended($0.outcome) } ?? .unknown }

    private func event(_ kind: ReviewEvent.Kind, _ entry: Entry) -> ReviewEvent {
        ReviewEvent(kind: kind, id: entry.review.id, title: entry.review.title, revision: entry.draft.revision, place: entry.place)
    }

    // MARK: Disk

    private static let entryFile = "review.json"
    private static let sourceFile = "source"
    private static let picturesFile = "pictures.json"
    private static let answerFile = "answer.json"

    private struct StoredPictures: Codable {
        let document: [String: Data]
        let cards: [String: Data]
    }

    private struct Stored: Codable {
        let review: Review
        let place: ReviewPlace
        let draft: ReviewDraft
        let openedAt: Date
        let later: Date?
        let files: [ReviewFile]?
    }

    /// load takes `directory` as the place reviews live and reads what an earlier run left there. A folder it cannot read
    /// is left alone.
    public func load(from directory: URL) {
        self.directory = directory
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
            if let answer: ReviewAnswer = read(Self.answerFile, in: folder) {
                answers.append(answer)
                clearEnded(folder)
            } else if let stored: Stored = read(Self.entryFile, in: folder), stored.review.id == id {
                open[id] = Entry(review: stored.review, place: stored.place, draft: stored.draft, files: stored.files, openedAt: stored.openedAt,
                                 later: stored.later)
            } else if !manager.fileExists(atPath: folder.appendingPathComponent(Self.entryFile).path),
                      !manager.fileExists(atPath: folder.appendingPathComponent(Self.answerFile).path) {
                try? manager.removeItem(at: folder)
            }
        }
        answers.sort { $0.endedAt < $1.endedAt }
        dropOldAnswers()
    }

    private func folder(_ id: UUID) -> URL? { directory?.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func read<T: Decodable>(_ name: String, in folder: URL) -> T? {
        (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write(_ data: Data, to name: String, of id: UUID) throws {
        guard let folder = folder(id) else { return }
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    private func saveEntry(_ entry: Entry) throws {
        let stored = Stored(review: entry.review, place: entry.place, draft: entry.draft, openedAt: entry.openedAt, later: entry.later,
                            files: entry.files)
        try write(JSONEncoder().encode(stored), to: Self.entryFile, of: entry.review.id)
    }

    private func saveAnswer(_ answer: ReviewAnswer) throws {
        try write(JSONEncoder().encode(answer), to: Self.answerFile, of: answer.id)
        folder(answer.id).map(clearEnded)
    }

    /// clearEnded leaves only the answer of an ended review.
    private func clearEnded(_ folder: URL) {
        for name in [Self.entryFile, Self.sourceFile, Self.picturesFile, "files"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func dropOldAnswers() {
        guard answers.count > Self.retainedAnswers else { return }
        for answer in answers.prefix(answers.count - Self.retainedAnswers) {
            if let folder = folder(answer.id) { try? FileManager.default.removeItem(at: folder) }
        }
        answers.removeFirst(answers.count - Self.retainedAnswers)
    }
}
