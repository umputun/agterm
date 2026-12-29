import Foundation

// MARK: - Control events

extension AppStore {
    /// Emits one window-scoped draft through the app-wide ring seam. The library-owned closure adds the
    /// window id; callers supply model identities and already-normalized kind-specific payloads.
    func emitControlEvent(_ kind: ControlEventKind, workspace: UUID? = nil, session: UUID? = nil,
                          payload: ControlEventPayload = ControlEventPayload()) {
        controlEventSink?(ControlEventDraft(
            kind: kind,
            workspace: workspace?.uuidString,
            session: session?.uuidString,
            payload: payload
        ))
    }

    /// emitOpenerRun records an `open` rule launched for a click in `session`'s `pane`; `path` is the file the
    /// command received and `host` the origin a remote click's copy came from.
    public func emitOpenerRun(session: Session, pane: String, path: String, selector: String, host: String? = nil) {
        emitControlEvent(.openerRun, workspace: workspace(forSession: session.id)?.id, session: session.id,
                         payload: ControlEventPayload(name: session.displayName, pane: pane, host: host,
                                                      path: path, selector: selector))
    }

    /// emitPageEvent records a script's event in the session that currently holds the page.
    public func emitPageEvent(_ event: PageEvent, from id: UUID, instance: UUID, in slot: HtmlOverlaySlot) {
        var payload = ControlEventPayload(name: slot.session.displayName)
        payload.instance = instance.uuidString
        payload.page = id.uuidString
        payload.event = event.name
        payload.data = event.data
        emitControlEvent(.page, workspace: slot.workspaceID, session: slot.session.id, payload: payload)
    }

    /// A page row can have several attached viewers. A handed-over overlay has one connected presenter.
    public func emitRemotePageEvent(_ event: PageEvent, from stream: PageServeStream, attachments: PageAttachmentBook,
                                    hub: PresentationHub) -> Bool {
        guard controlEventSink != nil else { return false }
        let slot: HtmlOverlaySlot
        let overlay: HtmlOverlay
        if let attachment = stream.attachment {
            guard attachments.streams[attachment.claim] === stream, let current = htmlOverlaySlot(stream.page),
                  current.session.id == attachment.session, current.session.content == .page,
                  let page = Self.htmlOverlay(in: current) else { return false }
            slot = current
            overlay = page
        } else {
            guard let current = presentedPageSlot(stream.page, hub: hub),
                  let page = current.session.remoteOverlays.slot(job: stream.page.uuidString)?.page?.overlay else { return false }
            slot = current
            overlay = page
        }
        guard case .file = overlay.source, overlay.javascript, overlay.replicaOf == nil else { return false }
        emitPageEvent(event, from: stream.page, instance: stream.instanceID, in: slot)
        return true
    }

    public func presentedPageSlot(_ page: UUID, hub: PresentationHub) -> HtmlOverlaySlot? {
        for workspace in workspaces {
            for session in workspace.sessions {
                guard let slot = session.remoteOverlays.slot(job: page.uuidString), slot.page?.overlay.id == page,
                      let owner = slot.owner, hub.isConnected(owner: owner) else { continue }
                return (session, slot.pane, workspace.id)
            }
        }
        return nil
    }

    func scheduleTreeChanged() {
        emitControlEvent(.treeChanged)
        scheduleCompanionsFlush()
    }

    func emitSessionCreated(_ session: Session, workspace: UUID) {
        emitControlEvent(.sessionCreated, workspace: workspace, session: session.id,
                         payload: ControlEventPayload(name: session.displayName, parent: session.parentID?.uuidString))
        emitRemoteVisibility(.remoteOpened, session: session, workspace: workspace)
        scheduleTreeChanged()
    }

    /// `remote.opened` / `remote.closed` describe the row's visibility, undo included, never the ssh
    /// connection's state, which the app cannot observe under the hold prompt.
    private func emitRemoteVisibility(_ kind: ControlEventKind, session: Session, workspace: UUID) {
        guard let host = session.remoteHost else { return }
        // a closing row's stream stopped earlier, in `releaseLeavingSession`
        if kind == .remoteOpened { onRemoteRowVisibility?(session, true) }
        emitControlEvent(kind, workspace: workspace, session: session.id,
                         payload: ControlEventPayload(name: session.displayName, host: host,
                                                      remoteSessionID: session.remoteSessionID))
    }

    /// `pane.split` / `pane.scratch` carry `shown`/`hidden`; callers emit only on a real transition.
    func emitPaneVisibility(_ kind: ControlEventKind, session: Session, shown: Bool) {
        emitControlEvent(kind, workspace: workspace(forSession: session.id)?.id, session: session.id,
                         payload: ControlEventPayload(name: session.displayName, status: shown ? "shown" : "hidden"))
    }

    /// `session.selected` fires on every change of this window's selection, whoever made it, a close
    /// reselecting included. A cleared selection carries no session; window focus is not a selection.
    func emitSessionSelected(previous: UUID?) {
        // a selection `preservingSelection` puts back keeps its snooze hold, so the moves in between never release it
        guard !restoringSelection else { return }
        releaseSnoozeHold()
        let selected = activeSession
        emitControlEvent(.sessionSelected, workspace: selected.flatMap { workspace(forSession: $0.id)?.id },
                         session: selected?.id,
                         payload: ControlEventPayload(name: selected?.displayName, previous: previous?.uuidString))
    }

    func emitSessionClosed(_ session: Session, workspace: UUID) {
        emitControlEvent(.sessionClosed, workspace: workspace, session: session.id,
                         payload: ControlEventPayload(name: session.displayName))
        emitRemoteVisibility(.remoteClosed, session: session, workspace: workspace)
        scheduleTreeChanged()
    }

    /// Records an accepted terminal/control notification in the app event ring and returns its effective
    /// title. An unresolved session returns nil and emits nothing. Delivery gating belongs to the caller.
    /// Only a `.control` one is published to attached viewers.
    @discardableResult
    public func recordNotificationEvent(forSession id: UUID, title: String, body: String,
                                        origin: NotificationOrigin = .terminal) -> String? {
        guard let session = session(withID: id), let workspace = workspace(forSession: id) else { return nil }
        let effectiveTitle = title.isEmpty ? session.displayName : title
        if origin == .control {
            presentationHub?.publish(.notify(PresentationNotify(title: effectiveTitle, body: body, pane: nil,
                                                                source: origin.rawValue)), session: id)
        }
        emitControlEvent(
            .notify,
            workspace: workspace.id,
            session: id,
            payload: ControlEventPayload(name: session.displayName, title: effectiveTitle, body: body)
        )
        return effectiveTitle
    }
}
