import Foundation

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
    public func endReview(_ id: UUID, _ outcome: ReviewOutcome, by route: ReviewRoute) -> ReviewFailure? {
        guard let store = reviewStore(id) else { return ReviewRegistry.shared.end(id, outcome, by: route) }
        return store.endReview(id, outcome, by: route)
    }

    func cancelReviews(where matching: (ReviewPlace) -> Bool) {
        for entry in ReviewRegistry.shared.reviews(where: matching) { _ = endReview(entry.review.id, .cancelled, by: .control) }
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
