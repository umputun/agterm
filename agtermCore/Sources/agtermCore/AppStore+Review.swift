import Foundation

/// SessionReview is an open review as its session holds it: on a pane, or on the whole session for a nil `pane`.
struct SessionReview: Equatable, Sendable {
    let id: UUID
    let pane: UUID?
}

/// StatusTimes is when a status was last set and when it took its value.
struct StatusTimes: Equatable {
    var changedAt: Date?
    var since: Date?
}

extension Session {
    /// reviewIndicator is the block the oldest open review puts on the session, nil with none.
    var reviewIndicator: AgentIndicator? {
        guard let review = openReviews.first else { return nil }
        let role: StatusPane? = review.pane.flatMap { $0 == splitPaneIdentity ? .right : $0 == terminalIdentity ? .left : nil }
        return AgentIndicator(status: .blocked, blink: true, statusPane: role)
    }

    /// reviewSlot is the slot a review of `pane` belongs in; `.some(nil)` is the whole session, nil a pane that is gone.
    func reviewSlot(_ pane: UUID?) -> OverlayPane?? {
        guard let pane else { return .some(nil) }
        if pane == openSplitIdentity { return .some(.right) }
        return pane == terminalIdentity ? .some(.left) : nil
    }

    /// holdsReview says whether the slot `pane` names, the session's for nil, holds a review here or on another screen.
    public func holdsReview(_ pane: OverlayPane?) -> Bool {
        let local = pane.map { paneOverlay($0)?.html } ?? htmlOverlay
        return (local ?? remoteOverlays.slot(pane)?.page?.overlay)?.source.reviewID != nil
    }

    /// showsReview says whether a slot holds review `id` here or on another screen, hidden or not.
    func showsReview(_ id: UUID) -> Bool {
        holdsReviewHere(id) || remoteOverlays.slots.contains { $0.owner != nil && $0.page?.overlay.source.reviewID == id }
    }

    func holdsReviewHere(_ id: UUID) -> Bool {
        htmlOverlay?.source.reviewID == id || OverlayPane.allCases.contains { paneOverlay($0)?.html?.source.reviewID == id }
    }

    /// placesReview says whether review `id` has a slot, one waiting for a viewer included.
    func placesReview(_ id: UUID) -> Bool {
        holdsReviewHere(id) || remoteOverlays.slots.contains { $0.page?.overlay.source.reviewID == id }
    }
}

extension AppStore {
    /// openReview saves `source` as a new review and shows it over `pane`, or over the whole session, which turns blocked.
    public func openReview(_ source: ReviewSource, in sessionID: UUID, pane: OverlayPane?, sizePercent: Int? = nil) -> Result<UUID, ReviewOpenError> {
        guard let session = session(withID: sessionID) else {
            source.discard()
            return .failure(ReviewOpenError(message: "no such session"))
        }
        let id = source.review.id
        let identity = pane.flatMap { $0 == .right ? session.splitPaneIdentity : session.terminalIdentity }
        guard pane == nil || identity != nil else {
            source.discard()
            return .failure(ReviewOpenError(message: PaneOverlayError.paneNotVisible))
        }
        let place = ReviewPlace(session: sessionID, pane: identity, window: windowID, sizePercent: sizePercent, fit: source.fit)
        do {
            try ReviewRegistry.shared.create(source, place: place)
        } catch {
            return .failure(ReviewOpenError(message: (error as? ReviewFailure)?.message ?? error.localizedDescription))
        }
        guard let entry = ReviewRegistry.shared.entry(id) else { return .failure(ReviewOpenError(message: "the review ended")) }
        if let failure = placeReview(entry, in: session, pane: pane) {
            ReviewRegistry.shared.discard(id)
            return .failure(ReviewOpenError(message: failure.message(pane: pane)))
        }
        let wasBlocked = session.agentIndicator.status == .blocked
        changeStatus(of: session, announce: true) {
            session.statusRestored = false
            session.openReviews.append(SessionReview(id: id, pane: identity))
        }
        if !wasBlocked, let waiting = identity ?? session.terminalIdentity { notePhoneWaiting(session, pane: waiting, blocked: true) }
        ReviewRegistry.shared.announceOpened(id)
        return .success(id)
    }

    /// endReview ends review `id` of a session here, a submit with `answers`, and closes its page. nil when it ended.
    public func endReview(_ id: UUID, _ outcome: ReviewOutcome, by route: ReviewRoute, with answers: ReviewAnswers? = nil) -> ReviewFailure? {
        let visited = ReviewRegistry.shared.entry(id)?.visit?.session
        if let failure = ReviewRegistry.shared.end(id, outcome, by: route, with: answers) { return failure }
        // a session inside its undo time is out of the tree but keeps its slots
        for session in workspaces.flatMap(\.sessions) + pendingCloseMembers().map(\.session)
        where session.id == visited || session.openReviews.contains(where: { $0.id == id }) {
            if let slot = htmlOverlaySlot(reviewing: id, in: session) {
                if let pane = slot { releasePaneOverlay(pane, of: session) } else { releaseOverlay(of: session) }
            }
            releaseRemoteReview(id, in: session)
            forgetReview(id, in: session)
        }
        return nil
    }

    /// keepReviewSize saves the size the user gave the panel of `session`'s review, over the one it opened with.
    func keepReviewSize(of session: Session) {
        guard let id = session.htmlOverlay?.source.reviewID else { return }
        ReviewRegistry.shared.setPanel(of: id) { $0.resize(session.overlaySizePercent, session.overlayPoints) }
    }

    /// fitReview sizes the panel of review `id`, opened to fit its content, until the user gives it a size.
    public func fitReview(_ id: UUID, points: OverlayPointSize) {
        guard let session = workspaces.lazy.flatMap(\.sessions).first(where: { $0.htmlOverlay?.source.reviewID == id }),
              let page = session.htmlOverlay,
              page.replicaOf != nil ? !page.isResized : ReviewRegistry.shared.entry(id)?.shownAt.fit == true else { return }
        session.overlaySizePercent = HudLayout.maxSizePercent
        session.overlayPoints = points
    }

    func htmlOverlaySlot(reviewing id: UUID, in session: Session) -> OverlayPane?? {
        if session.htmlOverlay?.source.reviewID == id { return .some(nil) }
        return OverlayPane.allCases.first { session.paneOverlay($0)?.html?.source.reviewID == id }.map { .some($0) }
    }

    /// forgetReview takes ended review `id` off `session`, which then shows its reported status again.
    func forgetReview(_ id: UUID, in session: Session) {
        guard ReviewRegistry.shared.entry(id) == nil, session.openReviews.contains(where: { $0.id == id }) else { return }
        changeStatus(of: session, announce: true) { session.openReviews.removeAll { $0.id == id } }
    }

    /// cancelReviews ends the reviews of panes that are closing, shown or not.
    func cancelReviews(ofPanes panes: [UUID], in session: Session) {
        for review in session.openReviews where review.pane.map(panes.contains) == true {
            _ = endReview(review.id, .cancelled, by: .control)
        }
    }

    /// keepReviews takes every review page out of its slot with the review still open, for a window that closes and may
    /// be opened again.
    public func keepReviews() { workspaces.flatMap(\.sessions).forEach(keepReviews) }

    /// keepReviews does the same for one session whose row goes and may return.
    func keepReviews(of session: Session) {
        let reviews = session.openReviews.map(\.id) + ReviewRegistry.shared.visitors(of: session.id)
        session.openReviews = []
        reviews.forEach(detachReview)
    }

    /// cancelReviews ends the reviews of this window whose pane is gone from `catalog` or whose detached session ended. It
    /// answers the sessions the catalog lacks, which an undone close may bring back. A live session listing no pane is
    /// between two catalog changes, and a Mac lists the panes of an ended one, which its next inventory may find running.
    func cancelReviews(goneFrom catalog: CatalogSnapshot) -> Set<UUID> {
        guard let windowID else { return [] }
        var gone: Set<UUID> = []
        for entry in ReviewRegistry.shared.reviews(where: { $0.window == windowID }) {
            guard let session = catalog.session(entry.place.session) else {
                gone.insert(entry.place.session)
                continue
            }
            let gone = session.panes.isEmpty
                ? session.fields.lifecycle == .ended && catalogDetachedSessions.contains(session.id)
                : entry.place.pane.map { pane in !session.panes.contains { $0.identity == pane } } ?? false
            if gone { _ = endReview(entry.review.id, .cancelled, by: .control) }
        }
        return gone
    }

    /// cancelReviews ends the reviews of this window on `sessions`, which are closed for good.
    func cancelReviews(ofSessions sessions: Set<UUID>) {
        guard let windowID, !sessions.isEmpty else { return }
        for entry in ReviewRegistry.shared.reviews(where: { $0.window == windowID && sessions.contains($0.session) }) {
            _ = endReview(entry.review.id, .cancelled, by: .control)
        }
    }

    /// adoptReviews takes over the reviews an earlier run left open, for a store that holds every session there is: their
    /// events go to this store, and one whose session is gone is cancelled.
    public func adoptReviews() {
        let registry = ReviewRegistry.shared, sessions = workspaces.flatMap(\.sessions)
        registry.onEvent = { [weak self] in self?.emitReview($0) }
        registry.onReady = { [weak self] in self?.reviewReady(inSession: $0.session) }
        let known = Set(sessions.map(\.id))
        for entry in registry.reviews(where: { !known.contains($0.session) }) { registry.end(entry.review.id, .cancelled, by: .control) }
        sessions.forEach(restoreReviews)
    }

    /// restoreReviews puts the open reviews of a loaded session back on it, blocked since they opened and with no alert.
    func restoreReviews(of session: Session) {
        let shown = Set(session.openReviews.map(\.id))
        var waiting: [ReviewRegistry.Entry] = []
        for entry in ReviewRegistry.shared.reviews(where: { $0.session == session.id && $0.window == windowID }) where !shown.contains(entry.review.id) {
            if session.reviewSlot(entry.place.pane) == nil, session.remoteHost == nil {
                ReviewRegistry.shared.end(entry.review.id, .cancelled, by: .control)
            } else {
                waiting.append(entry)
            }
        }
        guard let first = waiting.first else { return }
        session.openReviews += waiting.map { SessionReview(id: $0.review.id, pane: $0.place.pane) }
        if shown.isEmpty {
            session.reviewTimes = StatusTimes(changedAt: first.openedAt, since: first.openedAt)
            session.statusRestored = true
            session.autoFollowConsumed = true
        }
        showWaitingReviews(of: session)
    }

    /// showWaitingReviews places each open review that no slot shows yet, once its pane is shown and its slot is free. One
    /// whose slot no viewer took goes to the next placement pass, and another machine's that was refused here is asked for.
    func showWaitingReviews(of session: Session) {
        if session.refusedReview {
            session.refusedReview = false
            onReviewRoom?(session.id)
        }
        if session.remoteOverlays.slots.contains(where: { slot in
            slot.owner == nil && slot.page?.overlay.source.reviewID != nil && localSlotFree(slot.pane, in: session)
        }) { presentationHub?.scheduleOpenWork(session.id) }
        let registry = ReviewRegistry.shared
        for review in session.openReviews where !session.placesReview(review.id) && !registry.isDraining(review.id) {
            guard let entry = registry.entry(review.id), entry.visit == nil, let slot = session.reviewSlot(review.pane) else { continue }
            _ = placeReview(entry, in: session, pane: slot)
        }
        for review in registry.visitors(of: session.id) where !session.placesReview(review) && !registry.isDraining(review) {
            guard let entry = registry.entry(review), placeReview(entry, in: session, pane: nil) != nil else { continue }
            bringHome(review)
        }
    }

    /// placeWaitingReviews places them once the change that freed a slot of `session` is over.
    func placeWaitingReviews(of session: Session) {
        guard !session.openReviews.isEmpty || session.refusedReview || !ReviewRegistry.shared.visitors(of: session.id).isEmpty else { return }
        Task { [weak self, id = session.id] in self?.reviewReady(inSession: id) }
    }

    /// emitReview reports one change of a review of a session here.
    func emitReview(_ event: ReviewEvent) {
        let session = session(withID: event.place.session)
        emitControlEvent(event.eventKind, workspace: workspace(forSession: event.place.session)?.id, session: event.place.session,
                         payload: event.payload(name: session?.displayName, pane: session?.reviewSlot(event.place.pane)??.rawValue))
    }
}

extension ReviewEvent {
    var eventKind: ControlEventKind {
        switch kind {
        case .opened: return .reviewOpened
        case .changed: return .reviewChanged
        case .later: return .reviewLater
        case .ended: return .reviewEnded
        }
    }

    func payload(name: String? = nil, pane: String? = nil) -> ControlEventPayload {
        var payload = ControlEventPayload(name: name, pane: pane, title: title)
        payload.review = id.uuidString
        payload.revision = revision
        if case .ended(let outcome, let route) = kind {
            payload.outcome = outcome.rawValue
            payload.by = route.rawValue
        }
        return payload
    }
}
