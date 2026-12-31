import Foundation
import Observation

/// HeldQuestion is an agent's question held for the phone list while nobody is at a Mac. It is drawn nowhere,
/// answered through `question.answer`, and handed back to the agent once someone is back or opens the pane.
public struct HeldQuestion: Equatable, Sendable {
    public let ask: PendingAsk
    public let session: UUID
    public let pane: UUID
    public let window: WindowInfo.ID
    /// token chains the same agent's next step to this hold.
    public let token: String
}

/// CatalogQuestion is a held question as the phone list shows it: the ask the phone's answer card renders, the pane
/// it was held for, when the hold ends, in seconds since 1970, and the agent's text leading to it.
public struct CatalogQuestion: Codable, Equatable, Sendable {
    /// rowReserve is the room a session's catalog row takes in its frame beside its strings: ids, flags, panes.
    static let rowReserve = 16 * 1024

    public var ask: PresentationAsk
    public var pane: UUID
    public var expires: Double?
    public var context: String?

    public init(_ hold: HeldQuestion) {
        self.init(hold.ask, pane: hold.pane)
    }

    init(_ pending: PendingAsk, pane: UUID) {
        var ask = PresentationAsk(pending, pane: .identity(pane), owner: 0)
        ask.remaining = nil
        self.ask = ask
        self.pane = pane
        expires = pending.deadline?.timeIntervalSince1970
        context = pending.context
    }

    /// fits is whether `ask` can be listed in `session`'s row at all, without its context, beside the strings the row
    /// carries.
    @MainActor
    static func fits(_ ask: PendingAsk, pane: UUID, in session: Session) -> Bool {
        var question = CatalogQuestion(ask, pane: pane)
        question.context = nil
        let strings = [session.displayName, session.customName ?? "", session.effectiveCwd, session.context ?? ""]
        guard let asked = try? JSONEncoder().encode(question), let own = try? JSONEncoder().encode(strings) else { return false }
        return asked.count + own.count <= CatalogCodec.maxFrameBytes - rowReserve
    }
}

/// HeldAnswerOutcome is what became of a phone's answer: taken, or refused because the hold ended or the answer does
/// not fit the question.
public enum HeldAnswerOutcome: Equatable, Sendable {
    case accepted
    case ended
    case invalid
}

/// HeldQuestions keeps the questions held for the phone list and the phones' open-pane leases that keep new ones out.
/// A hold lives only while its hook polls: a hook killed hard, or one whose cancel never arrived, stops polling and
/// its hold is swept `pollGrace` later.
@MainActor @Observable
public final class HeldQuestions {
    /// pollGrace is how long a hold outlives its hook's last poll; the hook polls every half second at most.
    public static let pollGrace: TimeInterval = 10
    /// leaseSeconds is how long an open-pane lease lasts unrenewed; the phone renews well inside it.
    public static let leaseSeconds: TimeInterval = 30
    static let retainedLimit = 32

    private struct Finished {
        let id: String
        let result: ControlAskResult
        let window: WindowInfo.ID
        let token: String
    }

    private struct Lease {
        let pane: UUID
        var expires: Date
    }

    public private(set) var held: [HeldQuestion] = []
    // apart from `held`, or every poll would republish the lists that observe it
    @ObservationIgnored private var polled: [String: Date] = [:]
    @ObservationIgnored private var leases: [String: Lease] = [:]
    // a cleared viewer token stays dead for a lease's length, so a renewal that arrives late cannot revive it
    @ObservationIgnored private var cleared: [String: Date] = [:]
    @ObservationIgnored private var finished: [Finished] = []
    private let now: () -> Date
    /// onChange runs after the held set changes, so the hosts republish the list.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// heldPanes are the panes holding a question, by session.
    public var heldPanes: [UUID: Set<UUID>] { held.reduce(into: [:]) { $0[$1.session, default: []].insert($1.pane) } }
    /// onEnded runs for each hold that ends, however it ends.
    @ObservationIgnored var onEnded: ((HeldQuestion) -> Void)?
    /// onReleased runs for each hold that ends, for the host's own use; `onEnded` belongs to the phone push.
    @ObservationIgnored public var onReleased: ((HeldQuestion) -> Void)?

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// admits is whether a question for `pane` may be held: the host allows it, no phone has it open, and it holds no
    /// other question.
    public func admits(pane: UUID, viewed: Bool) -> Bool {
        !viewed && !phoneOpen(pane: pane) && !held.contains { $0.pane == pane }
    }

    /// phoneOpen is whether a phone has `pane` open under a live lease.
    public func phoneOpen(pane: UUID) -> Bool {
        let current = now()
        return leases.values.contains { $0.pane == pane && $0.expires > current }
    }

    /// hold keeps `ask` for the list and returns the token its agent's next step passes back.
    @discardableResult
    public func hold(_ ask: PendingAsk, session: UUID, pane: UUID, window: WindowInfo.ID) -> String {
        let token = UUID().uuidString
        polled[ask.id] = now()
        held.append(HeldQuestion(ask: ask, session: session, pane: pane, window: window, token: token))
        onChange?()
        return token
    }

    /// catalogQuestion is `session`'s held question as the list shows it.
    public func catalogQuestion(forSession session: UUID) -> CatalogQuestion? {
        held.first { $0.session == session }.map(CatalogQuestion.init)
    }

    /// question is the hold `id`, nil once it ended.
    public func question(_ id: String) -> HeldQuestion? {
        held.first { $0.ask.id == id }
    }

    /// issued is whether `token` came from a hold, live or finished, so the agent's next step is judged as a hold.
    public func issued(_ token: String) -> Bool {
        held.contains { $0.token == token } || finished.contains { $0.token == token }
    }

    /// result is `id`'s outcome for the hook's poll, pending while held, which also marks the hook alive; nil for an
    /// id this book never held.
    public func result(_ id: String) -> (result: ControlAskResult, window: WindowInfo.ID)? {
        if let hold = question(id) {
            polled[id] = now()
            return (ControlAskResult(result: .pending), hold.window)
        }
        return finished.first { $0.id == id }.map { ($0.result, $0.window) }
    }

    /// window is the window that owns `id`, live or finished, read without counting as the hook's poll.
    public func window(of id: String) -> WindowInfo.ID? {
        question(id)?.window ?? finished.first { $0.id == id }?.window
    }

    /// answer resolves the hold `id` with the phone's pick; refused once the hold ended, its hook stopped polling, or
    /// when the answer does not fit.
    public func answer(_ id: String, button: String, text: String?, selected: [String]?) -> HeldAnswerOutcome {
        let current = now()
        guard let hold = question(id), !hold.ask.expired(at: current),
              pollLive(id, at: current) else { return .ended }
        guard let result = hold.ask.validatedAnswer(buttonID: button, text: text, selected: selected) else { return .invalid }
        finish(id, result)
        return .accepted
    }

    /// cancel ends the hold `id`, whose agent then asks its question itself; false when it is not held.
    @discardableResult
    public func cancel(_ id: String) -> Bool {
        guard question(id) != nil else { return false }
        finish(id, ControlAskResult(result: .cancelled))
        return true
    }

    /// handBack ends every hold on `pane`, for a viewer arriving there.
    public func handBack(pane: UUID) {
        for hold in held where hold.pane == pane { cancel(hold.ask.id) }
    }

    /// open registers viewer `token` showing `pane` and hands its holds back; a token already cleared is refused.
    @discardableResult
    public func open(viewer token: String, pane: UUID) -> Bool {
        let current = now()
        prune(current)
        guard cleared[token].map({ $0 <= current }) ?? true else { return false }
        cleared[token] = nil
        leases[token] = Lease(pane: pane, expires: current.addingTimeInterval(Self.leaseSeconds))
        handBack(pane: pane)
        return true
    }

    /// close clears viewer `token`'s lease and keeps it from being renewed.
    public func close(viewer token: String) {
        let current = now()
        prune(current)
        leases[token] = nil
        cleared[token] = current.addingTimeInterval(Self.leaseSeconds)
    }

    /// sweep ends holds whose hook stopped polling or whose deadline passed, and drops expired leases.
    public func sweep() {
        let current = now()
        for hold in held where hold.ask.expired(at: current) || !pollLive(hold.ask.id, at: current) {
            finish(hold.ask.id, ControlAskResult(result: .cancelled))
        }
        prune(current)
    }

    private func pollLive(_ id: String, at current: Date) -> Bool {
        polled[id].map { current.timeIntervalSince($0) <= Self.pollGrace } ?? false
    }

    // readers compare expiry themselves; pruning only bounds the maps, so it rides on the writes as well as the sweep,
    // which runs only while a question is held
    private func prune(_ current: Date) {
        leases = leases.filter { $0.value.expires > current }
        cleared = cleared.filter { $0.value > current }
    }

    private func finish(_ id: String, _ result: ControlAskResult) {
        guard let index = held.firstIndex(where: { $0.ask.id == id }) else { return }
        let hold = held.remove(at: index)
        polled[id] = nil
        finished.append(Finished(id: id, result: result, window: hold.window, token: hold.token))
        if finished.count > Self.retainedLimit { finished.removeFirst() }
        onEnded?(hold)
        onReleased?(hold)
        onChange?()
    }
}
