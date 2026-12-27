import Foundation

/// AttachedReview is an open review of a row attached from another host, by where it was on that host.
struct AttachedReview {
    let id: UUID
    /// hold names this one wait for a row, since a later close of the same session keeps the same review again.
    let hold = UUID()
    let origin: AttachedOrigin
    /// pane is the host's pane it covers, nil for the whole session.
    let pane: UUID?
}

extension WindowLibrary {
    /// adoptReviews takes over the reviews an earlier run left open once every window of the launch is loaded: their events
    /// go to this library, and one whose window is gone, or no longer holds its session, is cancelled. A window that cannot
    /// be read may still hold it; one whose rows come from another host says so once its catalog is here.
    public func adoptReviews() {
        ReviewRegistry.shared.onEvent = { [weak self] in self?.emitReview($0) }
        ReviewRegistry.shared.onReady = { [weak self] place in
            place.window.flatMap { self?.stores[$0] }?.reviewReady(inSession: place.session)
        }
        cancelReviews(where: lostReviews())
    }

    /// lostReviews is which saved places nothing here can show again.
    func lostReviews() -> (ReviewPlace) -> Bool {
        let known = Set(windows.map(\.id))
        var held: [UUID: Set<UUID>] = [:]
        for window in windows where !window.isRemote {
            guard let snapshot = try? persistenceStore(for: window.id).loadChecked() else { continue }
            // a row attached from another host whose session ended is not restored
            held[window.id] = Set(snapshot.workspaces.flatMap { workspace in
                workspace.sessions.map(\.id) + (workspace.attached ?? []).map(\.session).filter { $0.ended != true }.map(\.id)
            })
        }
        return { place in
            guard let window = place.window, known.contains(window) else { return true }
            return held[window].map { !$0.contains(place.session) } ?? false
        }
    }

    /// endReview ends review `id` whether its window is open or closed.
    public func endReview(_ id: UUID, _ outcome: ReviewOutcome, by route: ReviewRoute, with answers: ReviewAnswers? = nil) -> ReviewFailure? {
        guard let store = reviewStore(id) else { return ReviewRegistry.shared.end(id, outcome, by: route, with: answers) }
        return store.endReview(id, outcome, by: route, with: answers)
    }

    /// closeReview does what the screen that shows review `id` asked, whether its window is open or closed.
    public func closeReview(_ id: UUID, _ exit: ReviewExit) -> ReviewFailure? {
        if let store = reviewStore(id) { return store.closeReview(id, exit) }
        switch exit {
        case .submit: return ReviewRegistry.shared.end(id, .submitted, by: .user)
        case .cancel: return ReviewRegistry.shared.end(id, .cancelled, by: .user)
        case .close: return ReviewRegistry.shared.end(id, .cancelled, by: .control)
        case .later: return .refused("the window of the review is closed")
        }
    }

    /// moveReview shows review `id` over session `target` of the window that holds it.
    public func moveReview(_ id: UUID, to target: UUID) async -> ReviewFailure? {
        let registry = ReviewRegistry.shared
        guard let store = reviewStore(id) else { return registry.entry(id) == nil ? registry.missing(id) : .refused("the window of the review is closed") }
        return await store.moveReview(id, to: target)
    }

    /// putReviewAside marks review `id` as one for later whether its window is open or closed.
    public func putReviewAside(_ id: UUID) async -> ReviewFailure? {
        guard let store = reviewStore(id) else { return ReviewRegistry.shared.setLater(of: id, Date()) }
        return await store.putReviewAside(id)
    }

    func cancelReviews(where matching: (ReviewPlace) -> Bool) {
        for entry in ReviewRegistry.shared.reviews(where: matching) { _ = endReview(entry.review.id, .cancelled, by: .control) }
    }

    /// keepAttachedReviews takes the open reviews off `row`, which closes with an undo on its host, and answers their holds.
    public func keepAttachedReviews(of row: Session, in store: AppStore) -> [UUID] {
        guard let origin = AttachedOrigin(row), !row.openReviews.isEmpty else { return [] }
        var kept: [AttachedReview] = []
        for review in row.openReviews {
            let pane = review.pane.map { AttachedOrigin.originPaneID(of: row, local: $0).flatMap(UUID.init(uuidString:)) }
            if case .some(nil) = pane { continue }
            kept.append(AttachedReview(id: review.id, origin: origin, pane: pane ?? nil))
        }
        attachedReviews += kept
        for review in row.openReviews where !kept.contains(where: { $0.id == review.id }) { _ = endReview(review.id, .cancelled, by: .control) }
        store.keepReviews(of: row)
        return kept.map(\.hold)
    }

    /// returnAttachedReviews puts the reviews kept from a host's session on `row`, which shows that session again.
    public func returnAttachedReviews(toRow id: UUID) {
        guard let store = store(forSession: id), let row = store.session(withID: id), let origin = AttachedOrigin(row) else { return }
        let back = attachedReviews.filter { $0.origin.shares(origin) && $0.origin.session == origin.session }
        guard !back.isEmpty else { return }
        attachedReviews.removeAll { review in back.contains { $0.id == review.id } }
        for review in back {
            let pane = review.pane.map { row.remotePresentation?.binding.localPane(forRemote: $0) }
            if case .some(nil) = pane {
                _ = endReview(review.id, .cancelled, by: .control)
                continue
            }
            ReviewRegistry.shared.setPlace(of: review.id) { ($0.session, $0.pane, $0.window) = (id, pane ?? nil, store.windowID) }
        }
        store.restoreReviews(of: row)
    }

    /// cancelAttachedReviews ends the reviews of `holds` that no row took back.
    public func cancelAttachedReviews(_ holds: [UUID]) {
        for review in attachedReviews where holds.contains(review.hold) { _ = endReview(review.id, .cancelled, by: .control) }
        attachedReviews.removeAll { holds.contains($0.hold) }
    }

    /// cancelAttachedReviews does the same after `wait` seconds.
    public func cancelAttachedReviews(_ holds: [UUID], after wait: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.cancelAttachedReviews(holds)
        }
    }

    /// holdsAttachedReviews is whether an open review of `holds` still waits for a row.
    public func holdsAttachedReviews(_ holds: [UUID]) -> Bool {
        attachedReviews.contains { holds.contains($0.hold) && ReviewRegistry.shared.entry($0.id) != nil }
    }

    private func reviewStore(_ id: UUID) -> AppStore? {
        ReviewRegistry.shared.entry(id)?.place.window.flatMap { stores[$0] }
    }

    private func emitReview(_ event: ReviewEvent) {
        if let store = event.place.window.flatMap({ stores[$0] }) { return store.emitReview(event) }
        onControlEvent?(controlEventRing.append(ControlEventDraft(kind: event.eventKind, window: event.place.window?.uuidString,
                                                                  session: event.place.session.uuidString,
                                                                  payload: event.payload())))
    }
}
