import agtermCore
import AppKit

extension agtermApp {
    /// makePanelSurface builds a panel pane's terminal, which takes the shown pane's lead.
    @MainActor
    static func makePanelSurface(for owner: Session, pane: SessionPanel.Pane, env: [String: String],
                                 library: WindowLibrary) -> GhosttySurfaceView {
        let shownID = owner.sessionPanel.flatMap { $0.handOver == nil ? $0.session : nil }
        let attachment = PanelAttachment(pane: pane, owner: owner) { [weak library] in
            shownID.flatMap { library?.store(forSession: $0)?.session(withID: $0) }
        }
        owner.onPanelPaneEnded = { pane in
            pane.source.remoteRow.flatMap { PaneLead.catalogPool?($0) }?.release(panelChannel(pane))
        }
        let lead = ZmxLeadAttachment(claim: true)
        let view = panelSurface(attachment, lead: lead, env: env, fontSize: attachment.shown()?.fontSize ?? owner.fontSize, library: library)
        ZmxLeadBook.shared.begin(lead, pane: pane.id, showing: shownPane(pane, over: owner, library: library))
        return view
    }

    @MainActor
    static func reattachPanelPane(_ old: GhosttySurfaceView, lead: ZmxLeadAttachment, cover: Bool, services: SurfaceServices) -> Bool {
        guard let attachment = old.panelAttachment, let owner = attachment.owner,
              owner[panelPane: attachment.pane.id] === old else { return false }
        let view = panelSurface(attachment, lead: lead, env: old.env,
                                fontSize: old.currentFontSize() ?? attachment.shown()?.fontSize, library: services.library)
        ZmxLeadBook.shared.begin(lead, pane: attachment.pane.id, reattaching: cover,
                                 showing: shownPane(attachment.pane, over: owner, library: services.library))
        // the old client's exit must not take out the pane the new one now shows
        _ = old.claimProcessExit()
        let hadFocus = old.window?.firstResponder === old
        owner.replacePanelSurface(attachment.pane.id, with: view)
        old.retireSurface()
        if hadFocus { view.focusAfterReparent() }
        return true
    }

    /// shownPane is the pane of this Mac that `pane` shows, whose own place says so.
    @MainActor
    private static func shownPane(_ pane: SessionPanel.Pane, over owner: Session, library: WindowLibrary) -> UUID? {
        guard let panel = owner.sessionPanel, panel.handOver != nil, case .remote(_, let origin, _) = pane.source else { return pane.sourcePane }
        let row = library.rowShowing(pane.sourcePane, ofSession: panel.session, origin: origin)
        if let local = row?.remotePresentation?.binding.localPane(forRemote: pane.sourcePane) { return local }
        // a session detached from a remote window comes back under these same pane ids
        return owner.remotePresentation?.binding.catalogOwned == true ? pane.sourcePane : nil
    }

    @MainActor
    private static func panelSurface(_ attachment: PanelAttachment, lead: ZmxLeadAttachment, env: [String: String],
                                     fontSize: Double?, library: WindowLibrary) -> GhosttySurfaceView {
        // an attach that cannot be written ends at once, so its pane leaves the panel as any ended one does
        let command = panelCommand(attachment.pane, lead: lead) ?? "/usr/bin/false"
        let view = GhosttySurfaceView(workingDirectory: NSHomeDirectory(), fontSize: fontSize.map(Float.init),
                                      command: command, autoFocus: true, env: env)
        view.panelAttachment = attachment
        let id = attachment.pane.id
        let source = attachment.pane.sourcePane
        view.onFocusChange = { [weak owner = attachment.owner] focused in
            guard focused, let index = owner?.panelIndex(id) else { return }
            owner?.sessionPanel?.secondFocused = index == 1
        }
        view.onExit = { [weak view] in
            guard let view, let owner = attachment.owner else { return }
            library.store(owning: owner)?.panelPaneEnded(view, in: owner.id)
        }
        view.onUserInputClearsStatus = { keystroke in
            if let owner = attachment.owner, owner.sessionPanel?.handOver != nil {
                library.store(owning: owner)?.reportPanelKey(keystroke, pane: source, forSession: owner.id)
                return
            }
            // by identity at each key, so a promoted or swapped pane is followed
            guard let shown = attachment.shown(), let role = shown.paneRole(forIdentity: source),
                  let store = library.store(forSession: shown.id) else { return }
            Self.typingClearsStatus(keystroke, pane: role == .left ? .left : .right, store: store, sessionID: shown.id)
        }
        view.onUserInput = { keystroke in
            guard let owner = attachment.owner else { return }
            library.store(owning: owner)?.noteUserActivity()
            if let panel = owner.sessionPanel, panel.handOver != nil, case .remote(_, let origin, _) = attachment.pane.source {
                // the origin clears its own badge on the reported key; the count of a row here is this Mac's
                guard let row = library.rowShowing(source, ofSession: panel.session, origin: origin) else { return }
                library.store(owning: row).map { Self.typingClearsBadge(keystroke, store: $0, sessionID: row.id) }
                return
            }
            guard let shown = attachment.shown(), let store = library.store(forSession: shown.id) else { return }
            Self.typingSeen(keystroke, store: store, sessionID: shown.id)
        }
        return view
    }

    @MainActor
    private static func panelCommand(_ pane: SessionPanel.Pane, lead: ZmxLeadAttachment) -> String? {
        switch pane.source {
        case .local(let daemon):
            return PaneLead.localEndpoint?().map { RemoteSession.localAttachCommand(endpoint: $0, daemon: daemon, lead: lead) }
        case .remote(let row, let origin, let daemon):
            return try? RemoteSession.attachPaneCommand(host: origin.host, endpoint: origin.endpoint, daemon: daemon,
                                                        session: origin.sessionName, pane: .left, lead: lead,
                                                        controlPath: PaneLead.catalogPool?(row)?.lease(panelChannel(pane)))
        }
    }

    /// panelChannel names a panel pane's use of a pooled connection, apart from the shown pane's own "pane:" one.
    private static func panelChannel(_ pane: SessionPanel.Pane) -> String { "panel:\(pane.id)" }
}
