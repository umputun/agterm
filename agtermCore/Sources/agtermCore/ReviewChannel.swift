import Foundation
import Observation

/// ReviewRequest is what a viewer asks of the review it shows, over that page's channel.
enum ReviewRequest: Codable, Equatable, Sendable {
    /// edit names the version of the file a note in a folder review was made on.
    case edit(ReviewEdit, revision: Int, version: Int? = nil)
    case submit(revision: Int)
    case cancel
    /// later takes a review shown over another session home, marked for later.
    case later
    /// close is a command that closes the page: a review over another session goes home, any other is cancelled.
    case close
    /// flushed answers `ReviewPush.flush`; without a token it is the last word of a screen that closes.
    case flushed(UUID?, ReviewFlush)
    /// refusedTextGone says that the text a screen could not save was given up, which may have stopped a move.
    case refusedTextGone
    /// unsent says whether the screen holds text that has not reached the origin.
    case unsent(Bool)
}

/// ReviewExit is how a screen lets go of the review it shows.
public enum ReviewExit: Equatable, Sendable {
    case submit, cancel
    /// later is for a review shown over another session, which goes back to its own one still open.
    case later
    /// close is a command's, which takes a review over another session home and cancels any other.
    case close
}

/// ReviewReceipt is the origin's answer to a request, with the draft's revision after it.
enum ReviewReceipt: Codable, Equatable, Sendable {
    case done(revision: Int)
    case failed(ReviewFailure)
}

/// ReviewPush is what the origin tells the viewer showing a review.
enum ReviewPush: Codable, Equatable, Sendable {
    /// refresh says the draft changed by other hands.
    case refresh
    /// flush stops the viewer's input and asks for everything not sent yet.
    case flush(UUID)
    /// resume gives the input back after the flush of that token came to nothing.
    case resume(UUID)
}

/// ReviewFlush is how a screen answered a flush.
public enum ReviewFlush: Codable, Equatable, Sendable {
    case saved
    /// unsaved is text the origin holds in memory because its disk refused it.
    case unsaved
    case refused(String)
    /// lost is a screen gone before it answered.
    case lost

    /// lossNotice is what the next screen of a review says after such a loss.
    public static let lossNotice = "The last text you typed may be missing"
}

/// ReviewLosses are the reviews of other machines whose last text typed on this one may never have reached them.
@MainActor
@Observable
final class ReviewLosses {
    static let shared = ReviewLosses()

    private var ids: [UUID] = []

    func note(_ id: UUID) {
        guard !ids.contains(id) else { return }
        ids = ids.suffix(31) + [id]
    }

    func contains(_ id: UUID) -> Bool { ids.contains(id) }

    func clear(_ id: UUID) {
        if ids.contains(id) { ids.removeAll { $0 == id } }
    }
}

/// ReviewState is a review as a viewer reads it.
public struct ReviewState: Codable, Equatable, Sendable {
    public let review: Review
    public var draft: ReviewDraft
    public var unsaved: Bool
    public let fit: Bool
    /// wholeFits says whether a diff can show whole files.
    public let wholeFits: Bool
    public let readable: Bool
    /// lossy says text typed on an earlier screen may be missing.
    public let lossy: Bool
    /// away says the review shows over another session than its own; an older origin leaves it out.
    public let away: Bool?
}

/// ReviewResource names what a viewer reads of a review, in place of a file path.
enum ReviewResource: String, Sendable {
    case state
    /// text is the document, or a patch with the lines around its changes, cards and notes.
    case text
    /// whole is a patch with whole files.
    case whole
    case pictures

    /// body is this part of review `id`, read off the main actor by the closure; nil for a review that is not open.
    @MainActor
    func body(of id: UUID, in registry: ReviewRegistry) -> (@Sendable () -> Data?)? {
        guard let entry = registry.entry(id) else { return nil }
        let source = registry.source(id)
        switch self {
        case .state:
            let state = ReviewState(review: entry.review, draft: entry.draft, unsaved: entry.unsaved, fit: entry.shownAt.fit,
                                    wholeFits: source?.wholeFits == true, readable: source != nil, lossy: registry.takeLoss(id),
                                    away: entry.visit == nil ? nil : true)
            return { try? JSONEncoder().encode(state) }
        case .text:
            let anchors = entry.review.cards.map(\.anchor) + entry.draft.notes.map(\.anchor)
            return {
                guard let source else { return nil }
                guard case .patch(let patch) = source.content else { return Data(source.text.utf8) }
                return Data(patch.view(around: anchors).utf8)
            }
        case .whole:
            return { source.flatMap { $0.wholeFits ? Data($0.text.utf8) : nil } }
        case .pictures:
            return { source.flatMap { try? JSONEncoder().encode($0.pictures) } }
        }
    }
}

/// ReviewShownFile is the file of a folder review on a screen, in the version shown there.
public struct ReviewShownFile: Equatable, Sendable {
    public let path: String
    public let version: Int
    /// refusal is why the version can get no note.
    public var refusal: String?

    public init(path: String, version: Int, refusal: String? = nil) {
        self.path = path
        self.version = version
        self.refusal = refusal
    }
}

private extension ReviewShownFile {
    // taking a note away makes no copy
    func refusal(of edit: ReviewEdit) -> String? { version(for: edit).flatMap { _ in edit.isBlankNote ? nil : refusal } }

    func version(for edit: ReviewEdit) -> Int? {
        guard case .note(let anchor, _) = edit, anchor.path == path else { return nil }
        return version
    }
}

/// ReviewHolder is where a screen reads and writes the review it shows: the registry on this machine, or a copy of one
/// held on another. Reading `current` is observed.
@MainActor
public protocol ReviewHolder: AnyObject {
    /// current is the draft to show and whether its last change is only in memory; nil once the review ended.
    var current: (draft: ReviewDraft, unsaved: Bool)? { get }
    /// problem is a refusal that arrived after `apply` took the edit.
    var problem: String? { get }
    /// pause is why the review takes no input now, nil while it does.
    var pause: String? { get }
    /// isAway is whether the review shows over another session than its own.
    var isAway: Bool { get }
    /// isSaving is whether an edit is on its way to the machine that keeps the review.
    var isSaving: Bool { get }
    /// isTyping is whether the open editor holds text that `apply` has not taken.
    var isTyping: Bool { get set }
    /// file is the file of a folder review a screen shows, whose version its notes are made on.
    var file: ReviewShownFile? { get set }
    /// returned are the notes refused after `apply` took them, each until a screen shows its text again.
    var returned: [ReviewNote] { get set }
    /// onOvertaken is told what other hands wrote on an item while an edit of it made here was on its way.
    var onOvertaken: (@MainActor (ReviewEdit) -> Void)? { get set }
    func apply(_ edit: ReviewEdit) -> ReviewFailure?
    /// undo puts an item back as `edit` has it, unless other hands change it first.
    func undo(_ edit: ReviewEdit) -> ReviewFailure?
    /// refusedTextIsGone says that the open editor, whose text `apply` refused, closed: what it stopped can go on.
    func refusedTextIsGone()
}

/// LocalReview is a review this machine's registry holds.
@MainActor
final class LocalReview: ReviewHolder {
    private let id: UUID
    private let registry: ReviewRegistry
    private(set) var problem: String?
    var isTyping = false
    var file: ReviewShownFile?
    var returned: [ReviewNote] = []
    var onOvertaken: (@MainActor (ReviewEdit) -> Void)?

    init(_ id: UUID, in registry: ReviewRegistry = .shared) {
        self.id = id
        self.registry = registry
        if registry.takeLoss(id) { problem = ReviewFlush.lossNotice }
    }

    var current: (draft: ReviewDraft, unsaved: Bool)? { registry.entry(id).map { ($0.draft, $0.unsaved) } }
    var pause: String? { nil }
    var isAway: Bool { registry.entry(id)?.visit != nil }
    var isSaving: Bool { false }

    func apply(_ edit: ReviewEdit) -> ReviewFailure? {
        problem = nil
        if let refusal = file?.refusal(of: edit) { return .refused(refusal) }
        if case .failure(let failure) = registry.apply(edit, to: id, version: file?.version(for: edit)) { return failure }
        return nil
    }

    func undo(_ edit: ReviewEdit) -> ReviewFailure? { apply(edit) }

    func refusedTextIsGone() { registry.retryMove(id) }
}

/// ShownReview is a review as a page first reads it, from this machine's registry or from the one that keeps it.
public struct ShownReview {
    public let holder: any ReviewHolder
    /// source is empty when the reviewed text is gone; the notes on it can still be sent or thrown away.
    public let source: ReviewSource
    public let isReadable: Bool
    /// wholeFits is whether a diff can show whole files.
    public let wholeFits: Bool

    /// read is nil when nothing keeps review `id`. One kept here is read once the page that had it before `screen` gave its
    /// last text.
    @MainActor
    public static func read(_ id: UUID, replica: ReviewReplica?, for screen: (any ReviewScreen)?) async -> ShownReview? {
        if let replica {
            try? await replica.load()
            return replica.state.map { ShownReview(replica, of: $0.review, source: replica.source, wholeFits: $0.wholeFits) }
        }
        if let last = ReviewRegistry.shared.screen(of: id), last !== screen { await last.part() }
        let source = ReviewRegistry.shared.source(id)
        return ReviewRegistry.shared.entry(id).map { ShownReview(LocalReview(id), of: $0.review, source: source, wholeFits: source?.wholeFits == true) }
    }

    /// notes is a review without its text, for ending one that is not shown; nil when nothing keeps it or it does not answer.
    @MainActor
    public static func notes(of id: UUID, replica: ReviewReplica?) async -> (review: Review, holder: any ReviewHolder)? {
        guard let replica else { return ReviewRegistry.shared.entry(id).map { ($0.review, LocalReview(id)) } }
        _ = try? await replica.readNotes()
        return replica.state.map { ($0.review, replica) }
    }

    private init(_ holder: any ReviewHolder, of review: Review, source: ReviewSource?, wholeFits: Bool) {
        self.holder = holder
        self.source = source ?? ReviewSource(review: review, text: "", content: .document("", blocks: false))
        isReadable = source != nil
        self.wholeFits = wholeFits
    }
}

/// ReviewReplica is a viewer's copy of a review held on another machine. It owns the page's channel, so what was typed
/// still arrives after the page itself is gone. It sends one edit at a time and shows every edit at once, keeping each
/// until the origin confirms it.
@MainActor
@Observable
public final class ReviewReplica: ReviewHolder {
    /// Item is what an edit sets; a newer edit of the same item replaces one still waiting.
    private enum Item: Hashable {
        case note(ReviewAnchor), card(String)

        init(_ edit: ReviewEdit) {
            switch edit {
            case .note(let anchor, _): self = .note(anchor)
            case .reply(let card, _): self = .card(card)
            }
        }

        /// held is the edit that writes what `draft` holds here.
        func held(in draft: ReviewDraft) -> ReviewEdit {
            switch self {
            case .note(let anchor): .note(anchor, draft.note(at: anchor) ?? "")
            case .card(let card): .reply(card: card, draft.replies[card] ?? ReviewReply())
            }
        }
    }

    public private(set) var state: ReviewState?
    public private(set) var source: ReviewSource?
    /// refusal is why the origin did not take the last edit it refused.
    private var refusal: String?
    /// unsaved is why the open editor's text could not be saved for the last flush.
    @ObservationIgnored private var unsaved: String?
    private var notice: String?
    /// paused is the flush that stopped the input; only its own resume gives it back.
    private var paused: UUID?
    private var isEnding = false
    @ObservationIgnored private var isEnded = false
    /// exiting is the request that lets go of the review, which outlives the page.
    @ObservationIgnored private var exiting: Task<ReviewFailure?, Never>?
    private var isClosing = false
    /// flushes tells a flush of this screen from one called off since.
    @ObservationIgnored private var flushes = 0
    /// outsideChanges counts the changes other hands made to the draft shown here.
    @ObservationIgnored private var outsideChanges = 0
    /// Pending is an edit not confirmed yet, with the version of the file it was made on.
    private struct Pending {
        let edit: ReviewEdit
        let version: Int?
        let isUndo: Bool
        /// isGivenUp is set on one that is not sent again when the origin did not take it.
        var isGivenUp = false
    }

    private var waiting: [Pending] = []
    private var sending: Pending?
    @ObservationIgnored public var file: ReviewShownFile?
    @ObservationIgnored public var returned: [ReviewNote] = []
    @ObservationIgnored public var onOvertaken: (@MainActor (ReviewEdit) -> Void)?
    @ObservationIgnored public var isTyping = false { didSet { tellUnsent() } }
    /// told is what the origin last heard of text held here.
    @ObservationIgnored private var told = false
    @ObservationIgnored private var telling: Task<Void, Never>?
    @ObservationIgnored private let client: PageServeClient
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var flushing: UUID?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var idle: [CheckedContinuation<Void, Never>] = []
    /// saveScreen has the screen hand over the text of its open editor and says why it could not.
    @ObservationIgnored public var saveScreen: (@MainActor () async -> String?)?
    /// asked is the flush whose screen has not handed its text over yet.
    @ObservationIgnored private var asked: UUID?

    public init(_ client: PageServeClient) {
        self.client = client
        client.onReviewPush = { [weak self] in self?.receive($0) }
    }

    public var pause: String? {
        if isEnding { return "Ending the review" }
        if isClosing { return "Saving before it closes" }
        return paused == nil ? nil : "Moving to another screen"
    }

    public var problem: String? {
        refusal ?? notice ?? (state.map { ReviewLosses.shared.contains($0.review.id) } == true ? ReviewFlush.lossNotice : nil)
    }

    public var isAway: Bool { state?.away == true }

    public var isSaving: Bool { sending != nil || !waiting.isEmpty }

    public var current: (draft: ReviewDraft, unsaved: Bool)? {
        guard let state else { return nil }
        var draft = state.draft
        for pending in [sending].compactMap(\.self) + waiting where !pending.isGivenUp { _ = draft.apply(pending.edit) }
        // the origin counts revisions, so the shown one is the last it confirmed
        draft.revision = state.draft.revision
        return (draft, state.unsaved)
    }

    /// versions are those the edits not confirmed yet were made on.
    public var versions: Set<Int> { Set(([sending].compactMap(\.self) + waiting).compactMap(\.version)) }

    // MARK: Reading

    /// load reads the review and its text.
    public func load() async throws {
        let state = try await readNotes()
        guard state.readable else { return }
        let text = try await read(.text), pictures = try JSONDecoder().decode(ReviewPictures.self, from: await read(.pictures))
        source = await Self.source(state, text: text, pictures: pictures)
    }

    /// readNotes reads the review alone, which the origin wants done before it takes any request.
    fileprivate func readNotes() async throws -> ReviewState {
        try await readState()
        guard let state else { throw PageServeClient.Failure.closed }
        if state.lossy { notice = ReviewFlush.lossNotice }
        return state
    }

    /// loadText reads a diff again: whole files, or the lines around its notes as they are now.
    public func loadText(whole: Bool) async throws {
        guard let state, let pictures = source?.pictures else { return }
        source = await Self.source(state, text: try await read(whole ? .whole : .text), pictures: pictures)
    }

    @concurrent
    private nonisolated static func source(_ state: ReviewState, text: Data, pictures: ReviewPictures) async -> ReviewSource {
        let text = String(decoding: text, as: UTF8.self)
        return ReviewSource(review: state.review, text: text, content: ReviewSource.content(text, of: state.review), pictures: pictures, fit: state.fit)
    }

    private func read(_ part: ReviewResource) async throws -> Data {
        var data = Data()
        for try await chunk in try await client.fetch(part.rawValue, current: { true }).chunks { data.append(chunk) }
        return data
    }

    private func readState() async throws {
        let fresh = try JSONDecoder().decode(ReviewState.self, from: await read(.state))
        // a read overtaken by a confirmed edit is older than what is already shown
        guard fresh.draft.revision >= state?.draft.revision ?? 0 else { return }
        let before = state?.draft
        if let before, before != fresh.draft { outsideChanges += 1 }
        state = fresh
        if let before { overtake(before, fresh.draft) }
    }

    /// overtake finds the items with an edit on its way that other hands changed: an undo of such an item is dropped, and
    /// with it the text it was to undo.
    private func overtake(_ before: ReviewDraft, _ fresh: ReviewDraft) {
        var landed = before
        if let sending { _ = landed.apply(sending.edit) }
        for item in Set(([sending].compactMap(\.self) + waiting).map { Item($0.edit) }) {
            let held = item.held(in: fresh)
            guard held != item.held(in: before), held != item.held(in: landed) else { continue }
            let isUndone = waiting.contains { $0.isUndo && Item($0.edit) == item }
            waiting.removeAll { $0.isUndo && Item($0.edit) == item }
            if let sending, Item(sending.edit) == item, sending.isUndo || isUndone { self.sending?.isGivenUp = true }
            onOvertaken?(held)
        }
    }

    private func receive(_ push: ReviewPush) {
        switch push {
        case .refresh:
            Task { try? await readState() }
        case .flush(let token):
            asked = token
            Task {
                await saveEditor()
                guard asked == token else { return }
                asked = nil
                flushing = token
                paused = token
                settle()
            }
        case .resume(let token):
            if asked == token { asked = nil }
            guard paused == token else { return }
            flushing = nil
            paused = nil
        }
    }

    // MARK: Writing

    public func apply(_ edit: ReviewEdit) -> ReviewFailure? { queue(edit, isUndo: false) }

    public func undo(_ edit: ReviewEdit) -> ReviewFailure? { queue(edit, isUndo: true) }

    private func queue(_ edit: ReviewEdit, isUndo: Bool) -> ReviewFailure? {
        guard let state else { return .refused("the connection to the review is gone") }
        guard !client.closed else {
            if !isEnded { ReviewLosses.shared.note(state.review.id) }
            return .refused("the connection to the review is gone")
        }
        guard pause == nil else { return .refused("the review takes no change now") }
        if let refusal = file?.refusal(of: edit) { return .refused(refusal) }
        let checked: ReviewEdit
        switch source?.content.check(edit, review: state.review) {
        case .success(let edit): checked = edit
        case .failure(let error): return .refused(error.message)
        case nil: return .refused("the reviewed text cannot be read")
        }
        (refusal, notice) = (nil, nil)
        ReviewLosses.shared.clear(state.review.id)
        waiting.removeAll { Item($0.edit) == Item(checked) }
        waiting.append(Pending(edit: checked, version: file?.version(for: checked), isUndo: isUndo))
        tellUnsent()
        send()
        return nil
    }

    public func refusedTextIsGone() {
        // the text of a returned note went with its editor
        if returned.isEmpty, refusal == file?.refusal { refusal = nil }
        Task { _ = await ask(.refusedTextGone) }
    }

    private var flushAnswer: ReviewFlush {
        if let problem = refusal ?? unsaved { return .refused(problem) }
        return !waiting.isEmpty ? .lost : state?.unsaved == true ? .unsaved : .saved
    }

    /// submit sends the answer as the user sees it now, once all of it is confirmed; nil when the origin took it. A change
    /// by other hands that arrives meanwhile calls it off.
    public func submit() async -> ReviewFailure? {
        await ending {
            let seen = outsideChanges
            await settled()
            if let refusal { return .refused(refusal) }
            guard let state else { return .unknown }
            guard waiting.isEmpty else { return .refused("the connection to the review is gone") }
            guard outsideChanges == seen else { return .stale(state.draft.revision) }
            let failure = await failure(of: .submit(revision: state.draft.revision))
            if case .stale = failure { try? await readState() }
            return failure
        }
    }

    public func cancel() async -> ReviewFailure? { await ending { await failure(of: .cancel) } }

    /// goHome has the review shown over its own session again by `request`, once everything typed here is confirmed.
    private func goHome(by request: ReviewRequest) async -> ReviewFailure? {
        await saveEditor()
        if let unsaved { return .refused(unsaved) }
        return await ending {
            await settled()
            if let refusal { return .refused(refusal) }
            guard waiting.isEmpty else { return .refused("the connection to the review is gone") }
            return await failure(of: request)
        }
    }

    /// exit lets go of the review the way the user or a command asked.
    public func exit(_ exit: ReviewExit) async -> ReviewFailure? {
        let request = Task { await letGo(exit) }
        exiting = request
        return await request.value
    }

    private func letGo(_ exit: ReviewExit) async -> ReviewFailure? {
        switch exit {
        case .submit: await submit()
        case .cancel: await cancel()
        case .later: await goHome(by: .later)
        case .close: isAway ? await goHome(by: .close) : await ending { await failure(of: .close) }
        }
    }

    // an ended review never takes input again
    private func ending(_ end: () async -> ReviewFailure?) async -> ReviewFailure? {
        isEnding = true
        let failure = await end()
        isEnded = failure == nil
        if failure != nil { isEnding = false }
        return failure
    }

    // every flush asks anew, since the text it was refused for may be gone by now
    private func saveEditor() async { unsaved = await saveScreen?() }

    /// finish closes the channel once everything typed is confirmed, and returns then; the page is gone.
    public func finish() async {
        await sendLast()
        client.close("the review page closed")
    }

    /// sendLast tells the origin that no more text comes from here, once everything typed is confirmed.
    public func sendLast() async {
        // the origin takes the page down before its answer is read here
        _ = await exiting?.value
        guard !isEnded else { return }
        await saveEditor()
        saveScreen = nil
        closing = true
        await settled()
        let answer = flushAnswer
        if !isEnded, let id = state?.review.id, answer != .saved, answer != .unsaved { ReviewLosses.shared.note(id) }
        _ = await ask(.flushed(nil, answer))
    }

    private func failure(of request: ReviewRequest) async -> ReviewFailure? {
        switch await ask(request) {
        case .done: return nil
        case .failed(let failure): return failure
        case nil: return .refused("the connection to the review is gone")
        }
    }

    private func ask(_ request: ReviewRequest) async -> ReviewReceipt? {
        guard let data = try? JSONEncoder().encode(request) else { return nil }
        do {
            return try JSONDecoder().decode(ReviewReceipt.self, from: Data(try await client.review(data).utf8))
        } catch PageServeClient.Failure.refused(let reason) {
            return .failed(.refused(reason))
        } catch PageServeClient.Failure.tooLarge {
            return .failed(.refused("the text is too long"))
        } catch {
            return nil
        }
    }

    private func send() {
        guard pump == nil else { return }
        pump = Task {
            while !waiting.isEmpty, let revision = state?.draft.revision {
                var pending = waiting.removeFirst()
                sending = pending
                let receipt = await ask(.edit(pending.edit, revision: revision, version: pending.version))
                pending = sending ?? pending
                sending = nil
                guard let receipt else {
                    putBack(pending)
                    break
                }
                guard await take(receipt, for: pending) else { break }
            }
            if !waiting.isEmpty, let id = state?.review.id { ReviewLosses.shared.note(id) }
            pump = nil
            settle()
            tellUnsent()
        }
    }

    /// tellUnsent reports to the origin whether edits made here are still unconfirmed.
    private func tellUnsent() {
        guard telling == nil else { return }
        telling = Task {
            while true {
                let unsent = isTyping || isSaving || refusal != nil
                guard unsent != told, await ask(.unsent(unsent)) != nil else { break }
                told = unsent
            }
            telling = nil
        }
    }

    // false when nothing more can be sent
    private func take(_ receipt: ReviewReceipt, for pending: Pending) async -> Bool {
        switch receipt {
        case .done(let revision):
            // a state read since then holds it, and maybe what came after it
            let shown = state?.draft.revision ?? 0
            if shown < revision { confirm(pending.edit, unsaved: false) }
            if shown == revision { state?.unsaved = false }
            if state?.draft.revision != revision { try? await readState() }
            return true
        case .failed(.notSaved):
            confirm(pending.edit, unsaved: true)
            return true
        case .failed(.stale):
            putBack(pending)
            do { try await readState() } catch { return false }
            return true
        case .failed(let failure):
            if let version = pending.version, case .note(let anchor, let text) = pending.edit {
                if file?.version == version { file?.refusal = failure.message }
                // a newer edit of the note is on its way and gets its own answer, and a note taken away has no text to lose
                if hasNewer(pending) || pending.edit.isBlankNote { return true }
                returned.removeAll { $0.anchor == anchor }
                returned.append(ReviewNote(anchor: anchor, text: text))
            }
            refusal = failure.message
            if case .refused = failure { return true }
            return false
        }
    }

    // an edit the origin did not take is still to come, unless a newer one of the same item is
    private func putBack(_ pending: Pending) {
        if !hasNewer(pending), !pending.isGivenUp { waiting.insert(pending, at: 0) }
    }

    private func hasNewer(_ pending: Pending) -> Bool { waiting.contains { Item($0.edit) == Item(pending.edit) } }

    private func confirm(_ edit: ReviewEdit, unsaved: Bool) {
        _ = state?.draft.apply(edit)
        state?.unsaved = unsaved
    }

    /// settled waits until every edit made here was answered, or the connection is gone.
    public func settled() async {
        guard pump != nil else { return }
        await withCheckedContinuation { idle.append($0) }
    }

    // what waits for the last edit to be answered
    private func settle() {
        guard pump == nil else { return }
        let waiters = idle
        idle = []
        for waiter in waiters { waiter.resume() }
        // `finish` answers for a flush that comes as the page goes
        guard let token = flushing, !closing else { return }
        flushing = nil
        let answer = flushAnswer
        Task { _ = await ask(.flushed(token, answer)) }
    }
}

extension ReviewReplica: ReviewScreen {
    public var name: String { "this device" }

    public func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        flushes += 1
        let mine = flushes
        Task {
            await saveEditor()
            if let unsaved { return done(.refused(unsaved)) }
            guard mine == flushes else { return done(.refused("it was called off")) }
            isClosing = true
            await settled()
            done(flushAnswer)
        }
    }

    public func resume() {
        flushes += 1
        isClosing = false
    }
}
