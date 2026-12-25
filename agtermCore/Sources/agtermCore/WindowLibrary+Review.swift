import Foundation

extension WindowLibrary {
    /// adoptReviews takes over the reviews an earlier run left open once every window of the launch is loaded: their events
    /// go to this library, and one whose session no window holds any more is cancelled. A window that cannot be read, or
    /// one whose rows come from another host, may still hold it, so nothing is cancelled then.
    public func adoptReviews() {
        ReviewRegistry.shared.onEvent = { [weak self] in self?.emitReview($0) }
        ReviewRegistry.shared.onReady = { [weak self] in self?.store(forSession: $0)?.reviewReady(inSession: $0) }
        guard !windows.contains(where: \.isRemote) else { return }
        var sessions: Set<UUID> = []
        for window in windows {
            guard let snapshot = try? persistenceStore(for: window.id).loadChecked() else { return }
            sessions.formUnion(snapshot.workspaces.flatMap(\.sessions).map(\.id))
        }
        cancelReviews { !sessions.contains($0.session) }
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
        guard let session = ReviewRegistry.shared.entry(id)?.place.session else { return nil }
        return stores.values.first { $0.session(withID: session) != nil || $0.pendingCloseSession(withID: session) != nil }
    }

    private func emitReview(_ event: ReviewEvent) {
        if let store = store(forSession: event.place.session) { return store.emitReview(event) }
        onControlEvent?(controlEventRing.append(ControlEventDraft(kind: event.eventKind, session: event.place.session.uuidString,
                                                                  payload: event.payload())))
    }
}
