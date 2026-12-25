import Foundation
import Observation

/// ReviewRequest is what a viewer asks of the review it shows, over that page's channel.
public enum ReviewRequest: Codable, Equatable, Sendable {
    case edit(ReviewEdit, revision: Int)
    case submit(revision: Int)
    case cancel
    /// flushed answers `ReviewPush.flush`; without a token it is the last word of a screen that closes.
    case flushed(UUID?, ReviewFlush)
}

/// ReviewReceipt is the origin's answer to a request, with the draft's revision after it.
public enum ReviewReceipt: Codable, Equatable, Sendable {
    case done(revision: Int)
    case failed(ReviewFailure)
}

/// ReviewPush is what the origin tells the viewer showing a review.
public enum ReviewPush: Codable, Equatable, Sendable {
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
    public static let lossNotice = "The last text typed on the other screen may be missing"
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
}

/// ReviewResource names what a viewer reads of a review, in place of a file path.
public enum ReviewResource: String, Sendable {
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
            let state = ReviewState(review: entry.review, draft: entry.draft, unsaved: entry.unsaved, fit: entry.place.fit,
                                    wholeFits: source?.wholeFits == true, readable: source != nil, lossy: registry.takeLoss(id))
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
    func apply(_ edit: ReviewEdit) -> ReviewFailure?
}

/// LocalReview is a review this machine's registry holds.
@MainActor
public final class LocalReview: ReviewHolder {
    private let id: UUID
    private let registry: ReviewRegistry
    public private(set) var problem: String?

    public init(_ id: UUID, in registry: ReviewRegistry = .shared) {
        self.id = id
        self.registry = registry
        if registry.takeLoss(id) { problem = ReviewFlush.lossNotice }
    }

    public var current: (draft: ReviewDraft, unsaved: Bool)? { registry.entry(id).map { ($0.draft, $0.unsaved) } }
    public var pause: String? { nil }

    public func apply(_ edit: ReviewEdit) -> ReviewFailure? {
        problem = nil
        if case .failure(let failure) = registry.apply(edit, to: id) { return failure }
        return nil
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
    }

    public private(set) var state: ReviewState?
    public private(set) var source: ReviewSource?
    /// refusal is why the origin did not take the last edit it refused.
    private var refusal: String?
    private var notice: String?
    /// paused is the flush that stopped the input; only its own resume gives it back.
    private var paused: UUID?
    private var isEnding = false
    private var isClosing = false
    /// outsideChanges counts the changes other hands made to the draft shown here.
    @ObservationIgnored private var outsideChanges = 0
    private var waiting: [ReviewEdit] = []
    private var sending: ReviewEdit?
    @ObservationIgnored private let client: PageServeClient
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var flushing: UUID?
    @ObservationIgnored private var closing = false
    @ObservationIgnored private var idle: [CheckedContinuation<Void, Never>] = []
    /// saveScreen has the screen hand over the text of its open editor and says why it could not.
    @ObservationIgnored public var saveScreen: (@MainActor () -> String?)?

    public init(_ client: PageServeClient) {
        self.client = client
        client.onReviewPush = { [weak self] in self?.receive($0) }
    }

    public var pause: String? {
        if isEnding { return "Ending the review" }
        if isClosing { return "Saving before it closes" }
        return paused == nil ? nil : "Moving to another screen"
    }

    public var problem: String? { refusal ?? notice }

    public var current: (draft: ReviewDraft, unsaved: Bool)? {
        guard let state else { return nil }
        var draft = state.draft
        for edit in [sending].compactMap(\.self) + waiting { _ = draft.apply(edit) }
        // the origin counts revisions, so the shown one is the last it confirmed
        draft.revision = state.draft.revision
        return (draft, state.unsaved)
    }

    // MARK: Reading

    /// load reads the review and its text.
    public func load() async throws {
        try await readState()
        guard let state else { throw PageServeClient.Failure.closed }
        if state.lossy { notice = ReviewFlush.lossNotice }
        guard state.readable else { return }
        let text = try await read(.text), pictures = try JSONDecoder().decode(ReviewPictures.self, from: await read(.pictures))
        source = await Self.source(state, text: text, pictures: pictures)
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
        if let state, state.draft != fresh.draft { outsideChanges += 1 }
        state = fresh
    }

    private func receive(_ push: ReviewPush) {
        switch push {
        case .refresh:
            Task { try? await readState() }
        case .flush(let token):
            if let problem = saveScreen?() { refusal = problem }
            flushing = token
            paused = token
            settle()
        case .resume(let token):
            guard paused == token else { return }
            flushing = nil
            paused = nil
        }
    }

    // MARK: Writing

    public func apply(_ edit: ReviewEdit) -> ReviewFailure? {
        guard let state, !client.closed else { return .refused("the connection to the review is gone") }
        guard pause == nil else { return .refused("the review takes no change now") }
        let checked: ReviewEdit
        switch source?.content.check(edit, review: state.review) {
        case .success(let edit): checked = edit
        case .failure(let error): return .refused(error.message)
        case nil: return .refused("the reviewed text cannot be read")
        }
        (refusal, notice) = (nil, nil)
        waiting.removeAll { Item($0) == Item(checked) }
        waiting.append(checked)
        send()
        return nil
    }

    private var flushAnswer: ReviewFlush {
        if let refusal { return .refused(refusal) }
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

    // an ended review never takes input again
    private func ending(_ end: () async -> ReviewFailure?) async -> ReviewFailure? {
        isEnding = true
        let failure = await end()
        if failure != nil { isEnding = false }
        return failure
    }

    /// finish closes the channel once everything typed is confirmed and a flush is answered; the page is gone.
    public func finish() {
        if let problem = saveScreen?() { refusal = problem }
        saveScreen = nil
        closing = true
        settle()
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
                let edit = waiting.removeFirst()
                sending = edit
                let receipt = await ask(.edit(edit, revision: revision))
                sending = nil
                guard let receipt else {
                    putBack(edit)
                    break
                }
                guard await take(receipt, for: edit) else { break }
            }
            pump = nil
            settle()
        }
    }

    // false when nothing more can be sent
    private func take(_ receipt: ReviewReceipt, for edit: ReviewEdit) async -> Bool {
        switch receipt {
        case .done(let revision):
            confirm(edit, unsaved: false)
            if state?.draft.revision != revision { try? await readState() }
            return true
        case .failed(.notSaved):
            confirm(edit, unsaved: true)
            return true
        case .failed(.stale):
            putBack(edit)
            do { try await readState() } catch { return false }
            return true
        case .failed(let failure):
            refusal = failure.message
            if case .refused = failure { return true }
            return false
        }
    }

    // an edit the origin did not take is still to come, unless a newer one of the same item is
    private func putBack(_ edit: ReviewEdit) {
        if !waiting.contains(where: { Item($0) == Item(edit) }) { waiting.insert(edit, at: 0) }
    }

    private func confirm(_ edit: ReviewEdit, unsaved: Bool) {
        _ = state?.draft.apply(edit)
        state?.unsaved = unsaved
    }

    private func settled() async {
        guard pump != nil else { return }
        await withCheckedContinuation { idle.append($0) }
    }

    // what waits for the last edit to be answered
    private func settle() {
        guard pump == nil else { return }
        let waiters = idle
        idle = []
        for waiter in waiters { waiter.resume() }
        guard flushing != nil || closing else { return }
        let token = closing ? nil : flushing
        flushing = nil
        let answer = flushAnswer
        Task {
            _ = await ask(.flushed(token, answer))
            if closing { client.close("the review page closed") }
        }
    }
}

extension ReviewReplica: ReviewScreen {
    public var name: String { "this device" }

    public func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        if let problem = saveScreen?() { return done(.refused(problem)) }
        isClosing = true
        Task {
            await settled()
            done(flushAnswer)
        }
    }

    public func resume() { isClosing = false }
}
