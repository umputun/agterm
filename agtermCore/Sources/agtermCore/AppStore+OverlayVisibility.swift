import Foundation

extension AppStore {
    /// setOverlaysHidden hides or shows a session's overlays: one pane's, or every program and page of the
    /// session for a nil `pane`. A hidden overlay keeps running and stays addressable. nil on success,
    /// including when nothing changed; `tree.changed` fires only on a change. A page shown on the presenting
    /// Mac is asked to change, and its reported state changes when that Mac answers.
    @discardableResult
    public func setOverlaysHidden(_ sessionID: UUID, pane: OverlayPane?, hidden: Bool) -> OverlayVisibilityFailure? {
        guard let session = session(withID: sessionID) else { return .unknownSession }
        // a panel on another Mac covers this session's other overlays, which must not change under it
        if pane == nil, session.remoteOverlays.slot(nil)?.panel != nil { return session.overlayVisibilityRefusal(nil) }
        let slots = session.hideableOverlaySlots(pane)
        let pages = session.remotePageSlots(pane)
        guard !slots.isEmpty || !pages.isEmpty else { return session.overlayVisibilityRefusal(pane) }
        writeOverlaysHidden(session, slots: slots, hidden: hidden)
        for slot in pages where slot.page?.effectiveHidden != hidden {
            sendRemotePageCommand(sessionID, pane: slot.pane, action: hidden ? .hide : .show)
        }
        return nil
    }

    /// toggleDisplayedOverlays is the user's own toggle: it hides the session-wide overlay and the displayed panes' while
    /// any is drawn, else shows them, and leaves an overlay on a terminal out of sight as it was.
    public func toggleDisplayedOverlays(_ sessionID: UUID) {
        guard let session = session(withID: sessionID) else { return }
        let slots = session.displayedOverlaySlots
        let hidden = session.displayedOverlayShown
        // an overlay behind the scratch would keep a session-wide one out of sight, and showing would do nothing
        if !hidden, slots.contains(nil), session.sessionCoverHeld {
            session.forgetSessionCoverHolds(of: OverlayPane.allCases.filter { !session.displayedPanes.contains($0) })
            scheduleTreeChanged()
        }
        writeOverlaysHidden(session, slots: slots, hidden: hidden)
    }

    /// revealSessionOverlay shows a hidden session-wide overlay and leaves pane visibility as it was.
    /// False, changing nothing, when it is not hidden or a shown pane overlay holds it.
    @discardableResult
    public func revealSessionOverlay(_ sessionID: UUID) -> Bool {
        guard let session = session(withID: sessionID), session.overlayHidden(nil), !session.sessionCoverHeld else {
            return false
        }
        writeOverlaysHidden(session, slots: [nil], hidden: false)
        return true
    }

    func writeOverlaysHidden(_ session: Session, slots: [OverlayPane?], hidden: Bool) {
        let changing = slots.filter { session.overlayHidden($0) != hidden }
        for slot in changing { session.setOverlayHidden(hidden, slot: slot) }
        if !changing.isEmpty { scheduleTreeChanged() }
        for page in session.replicaPages where changing.contains(page.pane) { onReplicaPageChanged?(page.page.id) }
    }

    /// toggleOverlaysHidden hides the scoped overlays when any of them is shown, otherwise shows them all.
    @discardableResult
    public func toggleOverlaysHidden(_ sessionID: UUID, pane: OverlayPane?) -> OverlayVisibilityFailure? {
        guard let session = session(withID: sessionID) else { return .unknownSession }
        return setOverlaysHidden(sessionID, pane: pane, hidden: session.anyOverlayShown(pane))
    }

    /// applyOverlayVisibility runs a control `mode` against the scoped overlays.
    @discardableResult
    public func applyOverlayVisibility(_ sessionID: UUID, pane: OverlayPane?,
                                       mode: OverlayVisibilityMode) -> OverlayVisibilityFailure? {
        // a page companion's page is never hidden, so showing it is already done
        if mode == .show, pane == nil, session(withID: sessionID)?.content == .page { return nil }
        switch mode {
        case .hide: return setOverlaysHidden(sessionID, pane: pane, hidden: true)
        case .show: return setOverlaysHidden(sessionID, pane: pane, hidden: false)
        case .toggle: return toggleOverlaysHidden(sessionID, pane: pane)
        }
    }

    /// hideHtmlOverlay hides page `id` from its own strip with a page's scope: a pane page hides its pane,
    /// a session-wide page the session's overlays. False once the page left its slot.
    @discardableResult public func hideHtmlOverlay(_ id: UUID) -> Bool {
        htmlPagePlace(id).map { hidePage(at: $0) } ?? false
    }

    func hidePage(at place: HtmlPagePlace) -> Bool {
        setOverlaysHidden(place.session.id, pane: place.placement.pane, hidden: true) == nil
    }

    func hiddenOverlaysNode(_ session: Session) -> [String]? {
        let names = session.hiddenOverlayNames
        return names.isEmpty ? nil : names
    }
}
