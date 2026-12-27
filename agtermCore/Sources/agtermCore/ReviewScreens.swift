import Foundation

/// ReviewScreen is what shows an open review: the page on this machine, or the channel to the machine showing it.
@MainActor
public protocol ReviewScreen: AnyObject {
    /// name says where the screen is, for a refusal.
    var name: String { get }
    /// flush saves all that was typed and says how that went. A screen on another machine, or of a review kept there, takes no input from then on.
    func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void)
    /// resume gives the input back after a flush that led to nothing.
    func resume()
    /// part takes the last of what was typed on a screen that lost the review, which it changes no more.
    func part() async
}

extension ReviewScreen {
    public func part() async {}
}

/// ReviewScreens is who shows each open review, and what is still to come from a screen that lost one.
@MainActor
final class ReviewScreens {
    /// late is a screen that did not answer at once.
    enum Move { case asked, late, ready }

    private struct Shown { weak var screen: (any ReviewScreen)? }

    private var shown: [UUID: Shown] = [:]
    /// moves are the reviews about to go to another screen, whose own one was asked to save.
    fileprivate var moves: [UUID: Move] = [:]
    /// refused are the reviews whose move their own screen called off, tried again once that may have changed.
    fileprivate(set) var refused: Set<UUID> = []
    /// drains are channels taken off their page, still delivering what was typed there.
    fileprivate(set) var drains: [UUID: PageServeStream] = [:]
    /// losses are the reviews some of whose text may never have arrived.
    fileprivate var losses: Set<UUID> = []

    fileprivate subscript(_ id: UUID) -> (any ReviewScreen)? {
        get { drains[id] ?? shown[id]?.screen }
        set {
            shown[id] = newValue.map { Shown(screen: $0) }
            moves[id] = nil
            refused.remove(id)
        }
    }

    fileprivate func setDrain(_ stream: PageServeStream?, of id: UUID) { drains[id] = stream }

    fileprivate func forget(_ id: UUID) {
        self[id] = nil
        losses.remove(id)
        drains.removeValue(forKey: id)?.shutdown()
    }
}

extension ReviewScreen {
    /// answer is what this screen says to a flush, a refusal once `limit` has passed.
    public func answer(within limit: Duration) async -> ReviewFlush {
        await firstAnswer(within: limit, orElse: .refused("it did not answer in time")) { flush($0) }
    }
}

/// firstAnswer is what `ask` answers, or `late` once `limit` has passed. What was asked goes on, and its answer is then dropped.
@MainActor
public func firstAnswer<Answer: Sendable>(within limit: Duration, orElse late: Answer,
                                          _ ask: (@escaping @MainActor (Answer) -> Void) -> Void) async -> Answer {
    await withCheckedContinuation { continuation in
        var waiting: CheckedContinuation<Answer, Never>? = continuation
        var timer: Task<Void, Never>?
        func finish(_ answer: Answer) {
            waiting?.resume(returning: answer)
            waiting = nil
            timer?.cancel()
        }
        ask { finish($0) }
        guard waiting != nil else { return }
        timer = Task {
            try? await Task.sleep(for: limit)
            finish(late)
        }
    }
}

extension ReviewRegistry {
    /// setScreen records that `screen` shows review `id` now.
    public func setScreen(_ screen: any ReviewScreen, of id: UUID) { screens[id] = screen }

    /// screen is what shows review `id` now, nil while nothing does.
    public func screen(of id: UUID) -> (any ReviewScreen)? { screens[id] }

    /// removeScreen forgets `screen`, unless another one shows the review by now.
    public func removeScreen(_ screen: any ReviewScreen, of id: UUID) {
        if screens[id] === screen { screens[id] = nil }
    }

    func forgetScreens(of id: UUID) { screens.forget(id) }

    /// isDraining is whether text for review `id` may still arrive from a screen that lost it; it is shown nowhere until then.
    func isDraining(_ id: UUID) -> Bool { screens.drains[id] != nil }

    func isDraining(_ id: UUID, from stream: PageServeStream) -> Bool { screens.drains[id] === stream }

    func drain(_ id: UUID, from stream: PageServeStream) { screens.setDrain(stream, of: id) }

    func drained(_ id: UUID, from stream: PageServeStream) {
        guard screens.drains[id] === stream else { return }
        screens.setDrain(nil, of: id)
        entry(id).map { onReady?($0.shownAt) }
    }

    /// noteLoss records that text typed for review `id` may be missing, which its next screen says once.
    public func noteLoss(_ id: UUID) {
        if entry(id) != nil { screens.losses.insert(id) }
    }

    /// takeLoss is whether text typed on an earlier screen of review `id` may be missing, true once per loss.
    public func takeLoss(_ id: UUID) -> Bool { screens.losses.remove(id) != nil }

    /// readyToMove is whether another screen can take review `id`: the one showing it has saved all that was typed there.
    /// It asks that screen once, and `onReady` says when to look again if the answer takes time. `stay` calls the move off.
    func readyToMove(_ id: UUID) -> Bool {
        guard !isDraining(id) else { return false }
        guard let screen = screens[id] else { return true }
        if let move = screens.moves[id] { return move == .ready }
        screens.moves[id] = .asked
        screen.flush { [weak self] answer in
            guard let self, let move = screens.moves[id], move != .ready else { return }
            guard answer == .saved else {
                screens.moves[id] = nil
                screens.refused.insert(id)
                return screen.resume()
            }
            screens.moves[id] = .ready
            if move == .late { entry(id).map { onReady?($0.shownAt) } }
        }
        if screens.moves[id] == .asked { screens.moves[id] = .late }
        return screens.moves[id] == .ready
    }

    /// stay keeps review `id` on the screen that shows it, which takes input again.
    func stay(_ id: UUID) {
        screens.refused.remove(id)
        if screens.moves.removeValue(forKey: id) != nil { screens[id]?.resume() }
    }

    /// retryMove looks again at a move of review `id` that its screen called off, after a saved change or once the text it could not save is gone.
    func retryMove(_ id: UUID) {
        if screens.refused.remove(id) != nil { entry(id).map { onReady?($0.shownAt) } }
    }

    /// submit ends review `id` through `end` for a command, with what is being typed on the screen that shows it. Without
    /// that text the review stays open and the answer says why, once when the screen that had it is gone. A `revision` that
    /// is already old is refused before the screen is asked, which can close the editor the user types in.
    public func submit(_ id: UUID, revision: Int? = nil, within limit: Duration = .seconds(3), end: () -> ReviewFailure?) async -> ReviewFailure? {
        if let revision, let draft = entry(id)?.draft, draft.revision != revision { return .stale(draft.revision) }
        guard screens[id] != nil else {
            return takeLoss(id) ? .refused("not submitted, the last text typed may be missing: submit again to send the review as it is") : end()
        }
        return await withLastText(of: id, orElse: "not submitted", within: limit, end)
    }

    /// withLastText runs `act` once the screen that shows review `id` saved all that was typed there. When it could not, or
    /// `act` fails, the screen takes input again and the answer, which starts with `refusal`, says why.
    func withLastText(of id: UUID, orElse refusal: String, within limit: Duration = .seconds(3), _ act: () -> ReviewFailure?) async -> ReviewFailure? {
        guard let screen = screens[id] else { return act() }
        let flush = await screen.answer(within: limit)
        if let problem = flush.problem {
            screen.resume()
            return .refused("\(refusal), the text typed on \(screen.name) is not saved: \(problem)")
        }
        guard screens[id].map({ $0 === screen }) ?? true else { return .refused("\(refusal), the review just moved to another screen") }
        guard let failure = act() else { return nil }
        screen.resume()
        return failure
    }
}

extension ReviewFlush {
    /// problem is why the text is not on the disk, nil when it is.
    public var problem: String? {
        switch self {
        case .saved: return nil
        case .unsaved: return "the disk refused it"
        case .refused(let reason): return reason
        case .lost: return "its connection closed first"
        }
    }
}
