import Foundation

// MARK: - Reviews shown by the viewers presenting a session, on the origin

extension AppStore {
    /// placeReview puts an open review in its slot: here where this machine shows the pane, else reserved for the viewer
    /// that does, which the next placement pass offers it to. nil when it is placed.
    func placeReview(_ entry: ReviewRegistry.Entry, in session: Session, pane: OverlayPane?) -> HtmlOverlayOpenFailure? {
        let page = HtmlOverlay(source: entry.review.page), place = entry.place
        guard session.remoteOverlays.slot(pane) == nil, !localOverlayHolds(pane, in: session) else { return .alreadyOpen }
        guard waitsForViewer(session, pane: place.pane), let source = Self.presentationSource(page.source) else {
            if let failure = openHtmlOverlay(session.id, pane: pane, overlay: page, sizePercent: place.sizePercent, points: place.points) {
                return failure
            }
            if place.hidden { session.setOverlayHidden(true, slot: pane) }
            return nil
        }
        if pane == nil, session.hudActive { closeHud(session.id) }
        let token = UUID().uuidString
        var held = RemotePage(overlay: page, token: token, claimDeadline: .distantPast)
        held.request = Self.pageRequest(page, source: source, token: token, pane: place.pane, sizePercent: place.sizePercent, points: place.points)
        held.hidden = place.hidden
        // the viewer fits an unsized one itself, as it does a picture
        let fits = pane == nil && place.fit
        var slot = RemoteOverlaySlot(job: page.id.uuidString, pane: pane, owner: nil,
                                     sizePercent: pane == nil ? fits ? HudLayout.maxSizePercent : place.sizePercent : nil, page: held)
        slot.presenterSized = fits
        slot.points = place.points
        session.remoteOverlays.reserve(slot)
        clearOverlayExitCode(pane, in: session)
        HtmlPageOutcomes.shared.register(page.id)
        scheduleTreeChanged()
        presentationHub?.scheduleOpenWork(session.id)
        return nil
    }

    /// waitsForViewer is whether a review of `pane` is for a viewer to show, one that cannot show it included: this
    /// machine draws nothing over a pane that another one leads.
    func waitsForViewer(_ session: Session, pane: UUID?) -> Bool {
        headless || presentationHub.map { $0.subscriberCount(session: session.id) > 0 } == true && presentsRemotely(session, paneIdentity: pane)
    }

    /// parkReview takes the open review in slot `job` back from a viewer that cannot show it, which gets it again only
    /// after the session's next lead report. The slot keeps it for the next screen. False when no open review is there.
    func parkReview(_ job: String, in session: Session) -> Bool {
        guard let slot = session.remoteOverlays.slot(job: job), let page = slot.page?.overlay, let review = page.source.reviewID,
              ReviewRegistry.shared.entry(review) != nil else { return false }
        guard let owner = slot.owner else { return true }
        withdrawRemotePage(page.id)
        if let hub = presentationHub {
            session.remoteOverlays.setRefusal(PageRefusal(owner: owner, lead: hub.leadReports(of: session.id)), job: job)
            hub.scheduleOpenWork(session.id)
        }
        return true
    }

    /// mayOffer is whether waiting review `id` can go to viewer `owner`: not to one that just could not show it, nor while
    /// the screen it left is still sending.
    func mayOffer(_ id: UUID, job: String, to owner: Int, in session: Session) -> Bool {
        guard let hub = presentationHub, !ReviewRegistry.shared.isDraining(id) else { return false }
        return session.remoteOverlays.refusals[job] != PageRefusal(owner: owner, lead: hub.leadReports(of: session.id))
    }

    /// reviewReady places the review of session `id` again, once its earlier screen has sent everything.
    func reviewReady(inSession id: UUID) {
        guard let session = session(withID: id) else { return }
        showWaitingReviews(of: session)
        presentationHub?.scheduleOpenWork(id)
    }

    /// closeLostPage closes page `page`, which its viewer cannot show any more; an open review waits for another screen.
    /// False when no slot here holds it.
    public func closeLostPage(_ page: UUID) -> Bool {
        for session in workspaces.flatMap(\.sessions) {
            guard let slot = session.remoteOverlays.slot(job: page.uuidString) else { continue }
            if !parkReview(slot.job, in: session) { closeRemoteOverlay(session.id, pane: slot.pane) }
            return true
        }
        return false
    }

    /// releaseRemoteReview takes ended review `id` down where a viewer shows it or is offered it.
    func releaseRemoteReview(_ id: UUID, in session: Session) {
        for slot in session.remoteOverlays.slots where slot.page?.overlay.source.reviewID == id {
            closeRemoteOverlay(session.id, pane: slot.pane)
        }
        for (job, candidate) in session.remoteOverlays.candidates where candidate.arriving?.page?.overlay.source.reviewID == id {
            dropPageCandidate(job, in: session)
        }
    }

    /// takeBackReviews empties the slots whose reviews viewers show, the reviews still open, for a session that leaves.
    func takeBackReviews(of session: Session) {
        for (job, candidate) in session.remoteOverlays.candidates where candidate.arriving?.page?.overlay.source.reviewID != nil {
            dropPageCandidate(job, in: session)
        }
        for slot in session.remoteOverlays.slots {
            guard let page = slot.page?.overlay, page.source.reviewID != nil else { continue }
            withdrawRemotePage(page.id)
            session.remoteOverlays.remove(job: slot.job)
        }
    }
}
