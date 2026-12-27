import Foundation

// MARK: - A review shown over another session than its own

extension AppStore {
    private static let visitPercent = 95

    /// moveReview shows open review `id` over session `target`, or back over its own one, with all that was typed so far.
    /// nil when it shows there, or will once the screen it leaves has sent its last text.
    public func moveReview(_ id: UUID, to target: UUID) async -> ReviewFailure? {
        let registry = ReviewRegistry.shared
        guard let entry = registry.entry(id) else { return registry.missing(id) }
        guard entry.shownAt.session != target else {
            unhideReview(id)
            return nil
        }
        if let refusal = visitRefusal(entry, to: target) { return .refused(refusal) }
        return await leavingSlot(of: entry, orElse: "not moved") {
            guard entry.place.session != target else {
                bringHome(id)
                return nil
            }
            if let refusal = visitRefusal(entry, to: target) { return .refused(refusal) }
            return visit(target, with: entry)
        }
    }

    /// putReviewAside marks review `id` as one for later, and brings it home when it is over another session.
    public func putReviewAside(_ id: UUID) async -> ReviewFailure? {
        guard let entry = ReviewRegistry.shared.entry(id), entry.visit != nil else {
            let failure = ReviewRegistry.shared.setLater(of: id, Date())
            if failure == nil { scheduleTreeChanged() }
            return failure
        }
        return await leavingSlot(of: entry, orElse: "not put aside") { endVisit(of: id, later: true) }
    }

    /// closeVisit answers a command that closes the overlay of `sessionID`, where a review of another session goes home once
    /// its text is saved. nil when none is shown there.
    public func closeVisit(over sessionID: UUID) async -> ControlResponse? {
        let registry = ReviewRegistry.shared
        guard let session = session(withID: sessionID), let id = registry.visitors(of: sessionID).first(where: session.placesReview),
              let entry = registry.entry(id) else { return nil }
        let failure = await leavingSlot(of: entry, orElse: "not closed") { endVisit(of: id, later: false) }
        return failure.map { ControlResponse(ok: false, error: $0.message) } ?? ControlResponse(ok: true, result: ControlResult(id: sessionID.uuidString))
    }

    /// closeReview ends review `id` or takes it home, as the screen that shows it asked.
    public func closeReview(_ id: UUID, _ exit: ReviewExit) -> ReviewFailure? {
        switch exit {
        case .submit: endReview(id, .submitted, by: .user)
        case .cancel: endReview(id, .cancelled, by: .user)
        case .later: endVisit(of: id, later: true)
        case .close where ReviewRegistry.shared.entry(id)?.visit != nil: endVisit(of: id, later: false)
        case .close: endReview(id, .cancelled, by: .control)
        }
    }

    /// endVisit brings review `id` home from the session it is over, put aside with `later`. A viewer can ask for it once its
    /// text is in memory, so a disk write that failed is tried again first.
    private func endVisit(of id: UUID, later: Bool) -> ReviewFailure? {
        guard ReviewRegistry.shared.entry(id)?.visit != nil else { return .refused("the review is over its own session") }
        if later, let failure = ReviewRegistry.shared.setLater(of: id, Date()) { return failure }
        guard ReviewRegistry.shared.saveAgain(id) else { return .refused("not closed, the disk refused what was typed") }
        bringHome(id)
        return nil
    }

    /// leavingSlot runs `act` once the review of `entry` can leave the slot that shows it with all that was typed there.
    private func leavingSlot(of entry: ReviewRegistry.Entry, orElse refusal: String, _ act: () -> ReviewFailure?) async -> ReviewFailure? {
        let registry = ReviewRegistry.shared, id = entry.review.id, page = reviewPage(id)
        guard !registry.isDraining(id) else { return .refused("\(refusal), its last screen is still sending what was typed there") }
        return await registry.withLastText(of: id, orElse: refusal) {
            guard let now = registry.entry(id) else { return registry.missing(id) }
            guard now.visit?.session == entry.visit?.session, reviewPage(id) == page, !registry.isDraining(id) else {
                return .refused("\(refusal), the review just moved to another screen")
            }
            guard registry.saveAgain(id) else { return .refused("\(refusal), the disk refused what was typed") }
            return act()
        }
    }

    private func visitRefusal(_ entry: ReviewRegistry.Entry, to target: UUID) -> String? {
        guard entry.place.session != target else { return nil }
        guard entry.visit == nil else { return "the review is over another session: move it back to its own one first" }
        guard session(withID: entry.place.session)?.openReviews.contains(where: { $0.id == entry.review.id }) == true else {
            return "the review's own session is closed"
        }
        guard let session = session(withID: target) else { return "the session is not in the window of the review" }
        if session.remoteHost != nil { return "a session of another host cannot show a review kept here" }
        if session.content == .page { return "a page companion shows only its own page" }
        let isTaken = session.remoteOverlays.slot(nil) != nil || localOverlayHolds(nil, in: session)
        return isTaken || !ReviewRegistry.shared.visitors(of: target).isEmpty ? HtmlOverlayOpenFailure.alreadyOpen.message(pane: nil) : nil
    }

    private func visit(_ target: UUID, with entry: ReviewRegistry.Entry) -> ReviewFailure? {
        let registry = ReviewRegistry.shared, id = entry.review.id
        // one that fills its session or a pane leaves a margin here, which shows that it is a guest
        let hasSize = entry.place.fit || entry.place.pane == nil && entry.place.sizePercent != nil
        var visit = ReviewPlace(session: target, pane: nil, window: windowID, sizePercent: hasSize ? entry.place.sizePercent : Self.visitPercent,
                                fit: entry.place.fit)
        if hasSize { visit.points = entry.place.points }
        if let failure = registry.setLater(of: id, nil) { return failure }
        if let session = shownSession(entry.place.session) { takeOut(id, from: session) }
        registry.setVisit(of: id, visit)
        scheduleTreeChanged()
        if let session = session(withID: target) { showWaitingReviews(of: session) }
        guard registry.entry(id)?.visit == nil else { return nil }
        _ = registry.setLater(of: id, entry.later)
        return .refused("the session cannot show the review now")
    }

    /// bringHome takes review `id` off the session it is over; its own one shows it once this change is over.
    func bringHome(_ id: UUID) {
        guard let entry = ReviewRegistry.shared.entry(id), entry.visit != nil else { return }
        detachReview(id)
        if let home = session(withID: entry.place.session) { placeWaitingReviews(of: home) }
    }

    /// detachReview takes open review `id` out of the slot that holds it and ends its visit, with nothing shown again.
    func detachReview(_ id: UUID) {
        guard let entry = ReviewRegistry.shared.entry(id) else { return }
        ReviewRegistry.shared.setVisit(of: id, nil)
        scheduleTreeChanged()
        if let session = shownSession(entry.shownAt.session) { takeOut(id, from: session) }
    }

    /// takeOut empties the slot of `session` that holds open review `id`. A viewer that shows it still sends what was typed.
    private func takeOut(_ id: UUID, from session: Session) {
        for (job, candidate) in session.remoteOverlays.candidates where candidate.arriving?.page?.overlay.source.reviewID == id {
            dropPageCandidate(job, in: session)
        }
        for slot in session.remoteOverlays.slots {
            guard let page = slot.page?.overlay, page.source.reviewID == id else { continue }
            withdrawRemotePage(page.id)
            trackingSlots(of: session) { session.remoteOverlays.remove(job: slot.job) }
            HtmlPageOutcomes.shared.dismiss(page.id)
        }
        guard let pane = htmlOverlaySlot(reviewing: id, in: session),
              let page = pane.map({ session.paneOverlay($0)?.html }) ?? session.htmlOverlay, page.replicaOf == nil else { return }
        takeLocalPage(page.id.uuidString, in: session)
        HtmlPageOutcomes.shared.dismiss(page.id)
    }

    /// shownSession also finds a session inside its undo time, which keeps its slots.
    private func shownSession(_ id: UUID) -> Session? { session(withID: id) ?? pendingCloseSession(withID: id) }

    private func reviewPage(_ id: UUID) -> UUID? {
        guard let entry = ReviewRegistry.shared.entry(id), let session = shownSession(entry.shownAt.session) else { return nil }
        if let slot = session.remoteOverlays.slots.first(where: { $0.page?.overlay.source.reviewID == id }) { return slot.page?.overlay.id }
        return htmlOverlaySlot(reviewing: id, in: session).flatMap { pane in (pane.map { session.paneOverlay($0)?.html } ?? session.htmlOverlay)?.id }
    }

    private func unhideReview(_ id: UUID) {
        guard let entry = ReviewRegistry.shared.entry(id) else { return }
        let session = shownSession(entry.shownAt.session)
        let remote = session?.remoteOverlays.slots.first { $0.page?.overlay.source.reviewID == id }
        // a viewer asked to hide it may not have said yet that it did
        guard entry.shownAt.hidden || remote?.page?.effectiveHidden == true else { return }
        ReviewRegistry.shared.setPanel(of: id) { $0.hidden = false }
        scheduleTreeChanged()
        guard let session else { return }
        if let pane = htmlOverlaySlot(reviewing: id, in: session) { return writeOverlaysHidden(session, slots: [pane], hidden: false) }
        // one that waits for its slot or for a viewer comes back shown
        guard let remote else { return }
        if remote.owner == nil {
            session.remoteOverlays.updatePage(remote.job) { $0.show() }
        } else {
            sendRemotePageCommand(session.id, pane: remote.pane, action: .show)
        }
    }
}
