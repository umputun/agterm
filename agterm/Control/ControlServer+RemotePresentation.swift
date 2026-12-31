import Foundation
import os
import agtermCore

private let remoteLogger = Logger(subsystem: "com.umputun.agterm", category: "RemotePresentation")

/// The viewer's side of a mirrored HUD: the origin's panel shown through this app's own HUD path, so it is
/// sized to this Mac's pane, painted by the bundled helper, and comes down on this Mac's own timer.
extension ControlServer {
    /// Opens `session`'s presentation stream to its origin. A session that is not attached, or whose stream
    /// is already up, is left alone; a failure here never touches the terminal attach.
    func startRemotePresentation(for session: Session) {
        let id = session.id
        guard remoteClients[id] == nil, let host = session.remoteHost,
              let binding = session.remotePresentation?.binding, session.remotePresentation?.originEnded != true else { return }
        let pool = catalogPool(forSession: id)
        let path = pool?.lease("present:\(id)")
        let argv: [String]
        do {
            argv = try RemoteSession.presentCommand(host: host, session: binding.remoteSessionID, controlPath: path)
        } catch {
            remoteLogger.error("no presentation stream for \(id, privacy: .public): the origin's session id cannot be sent")
            return
        }
        let transport = pool.flatMap { pool in path.map { PooledTransport(pool: pool, path: $0, inner: remoteTransport) } }
        // a Mac's page root has no stream of its own, so its version is unset; zmx present predates page attachment and
        // the hello is the capability check
        let observer = Self.observesMembershipOnly(session, binding: binding)
        let client = RemotePresentationClient(argv: argv, presentationVersion: observer ? PresentationCodec.version : binding.presentationVersion,
                                              transport: transport ?? remoteTransport,
                                              effects: observer ? observerEffects(for: id) : remoteEffects(for: id),
                                              now: hudClock, observer: observer, acceptsFiles: true,
                                              firstFrameAfter: transport == nil ? Self.sshLoginWait : nil)
        remoteClients[id] = client
        renewOpenerConnection(id)
        // a new stream follows nothing before its snapshot
        library.store(forSession: id)?.setFollowsCompanions(false, forSession: id)
        library.store(forSession: id)?.onOriginFrame = { [weak self] session, body in
            MainActor.assumeIsolated { self?.sendToOrigin(body, forSession: session) ?? false }
        }
        ZmxLeadBook.shared.onChange = { [weak self] in self?.paneLeadsChanged() }
        client.start()
        startRemoteTick()
    }

    /// sshLoginWait bounds a direct stream's wait for its hello, which includes a login that may wait on the user at an
    /// agent prompt; a pooled stream's login is the pool's, with its own limit.
    static let sshLoginWait: TimeInterval = 120

    func reconnectSession(_ target: String?, window: String?) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            if let pool = catalogPool(forSession: id), pool.paused {
                let window = library.windowID(for: store)?.uuidString ?? ""
                return ControlResponse(ok: false, error: "the window's logins to \(pool.host) are paused after the SSH agent refused one: "
                                                         + "run window remote reconnect \(window)")
            }
            guard reconnectStream(id) else {
                return ControlResponse(ok: false, error: "session has no stream to its origin to reconnect")
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    /// sendToOrigin hands a `status.clear` or `status.seen` to an origin that agreed the kind, from the presenter or
    /// from a Mac the origin knows leads one of its panes. A key typed in a panel goes to the origin that opened it.
    func sendToOrigin(_ body: PresentationFrame.Body, forSession id: UUID) -> Bool {
        // a panel stays on the Mac that opened it when another takes the session's lead
        if case .panelTyped = body {
            remoteClients[id]?.answer(body)
            return remoteClients[id] != nil
        }
        guard let client = remoteClients[id], client.originSupports(PresentationHub.statusClearKind),
              library.store(forSession: id)?.session(withID: id)?.remotePresentation?.mode == .presenter || client.claimsLead
        else { return false }
        client.answer(body)
        return true
    }

    /// noteRemotePaneEnded shows the ended notice over a remote pane whose attach ended. A stream up to an origin
    /// that sends `ended` is pinged first: an `ended` the origin queued ahead of its answer closes the row unseen.
    func noteRemotePaneEnded(_ pane: UUID, in session: Session) {
        guard heldSession(session.id) === session, let host = session.remoteHost, !session.ended,
              let state = session.remotePresentation, !state.originEnded, state.binding.daemonsByPane[pane] != nil
        else { return }
        let book = RemoteEndBook.shared
        // a restored row's origin may no longer have the session; its relaunch check decides, not this exit
        if session.awaitsOriginCheck {
            book.settle(pane: pane, session: session.id, host: host, name: session.displayName)
            return
        }
        if !state.binding.catalogOwned, let client = remoteClients[session.id],
           client.originSupports(PresentationHub.endedKind), client.ping() {
            book.settle(pane: pane, session: session.id, host: host, name: session.displayName)
        } else {
            book.show(pane: pane, session: session.id, host: host, name: session.displayName)
        }
    }

    /// resolveRemoteEnd shows the notices `id` holds back, unless its relaunch origin check, which closes a row the
    /// origin no longer has, is still to answer.
    func resolveRemoteEnd(_ id: UUID) {
        guard library.store(forSession: id)?.session(withID: id)?.awaitsOriginCheck != true else { return }
        RemoteEndBook.shared.resolved(session: id)
    }

    /// originSessionEnded closes the replicas of row `id`, whose origin removed the session for good.
    func originSessionEnded(_ id: UUID) {
        stopRemotePresentation(id)
        RemoteEndBook.shared.clear(session: id)
        guard let store = library.store(forSession: id) else { return }
        agtermApp.closeEndedRemoteRow(store: store, sessionID: id)
    }

    func stopRemotePresentation(_ id: UUID) {
        // nothing will answer a pending ping now, so its notice shows
        resolveRemoteEnd(id)
        forgetCompanionFollow(id)
        remoteClients.removeValue(forKey: id)?.stop()
        endOpenerConnection(id)
        linkForwards.release(row: id)
        catalogPool(forSession: id)?.release("present:\(id)")
    }

    func stopRemotePresentations() {
        for client in remoteClients.values { client.stop() }
        remoteClients.removeAll()
        for id in Array(remoteConnectionIDs.keys) { endOpenerConnection(id, quietly: true) }
        companionFollow.rows.removeAll()
        linkForwards.stopAll()
        remoteTick?.cancel()
        remoteTick = nil
    }

    /// A soft close hides the row while its panes live on for undo, and undo or a restored workspace brings
    /// it back without passing through the attach, so the client follows the row and not the attach.
    func remoteRowVisibilityChanged(_ session: Session, shown: Bool) {
        if shown {
            // an unchecked page's stream starts with the page, whose binding replaces the state a stream reported
            if session.content != .page || !session.awaitsOriginCheck { startRemotePresentation(for: session) }
            // a check that ended while the row was closed never settled it
            if session.awaitsOriginCheck, let host = session.remoteHost { startRestoredOriginCheck(host) }
        } else {
            stopRemotePresentation(session.id)
        }
    }

    /// observesMembershipOnly says `session` is a page root attached from a Mac: the origin shows the page's asks and
    /// picks itself, so the row follows only its companion membership and keeps its page channel's state.
    static func observesMembershipOnly(_ session: Session, binding: RemoteBinding) -> Bool {
        session.content == .page && session.parentID == nil && !binding.originHeadless && !binding.catalogOwned
    }

    private func observerEffects(for id: UUID) -> RemotePresentationEffects {
        RemotePresentationEffects(
            status: { _ in }, snapshotStatus: { _ in }, hud: { _ in }, notify: { _ in },
            connection: { [weak self] connection in
                self?.companionStreamChanged(connection, forSession: id)
                self?.library.store(forSession: id)?.setRemoteStreamPaused(connection.pausesStream, forSession: id)
            },
            companions: { [weak self] companions in self?.applyOriginCompanions(companions, forSession: id) },
            inUse: { [weak self] in self?.macInUse() },
            ended: { [weak self] in self?.forgetCompanionFollow(id) },
            warn: { reason in remoteLogger.info("membership stream for \(id, privacy: .public): \(reason, privacy: .public)") })
    }

    private func remoteEffects(for id: UUID) -> RemotePresentationEffects {
        RemotePresentationEffects(
            status: { [weak self] status in
                self?.library.store(forSession: id)?.applyRemoteStatus(status, forSession: id)
            },
            snapshotStatus: { [weak self] status in
                self?.library.store(forSession: id)?.applyRemoteSnapshotStatus(status, forSession: id)
            },
            hud: { [weak self] hud in self?.showRemoteHud(hud, forSession: id) },
            notify: { [weak self] notify in
                guard let store = self?.library.store(forSession: id), let session = store.session(withID: id) else { return }
                store.armRemoteSeen(forSession: id)
                // `.mirrored`, so this Mac's own hub never relays it onward
                NotificationManager.shared.send(toSession: session, title: notify.title, body: notify.body,
                                                origin: .mirrored)
            },
            connection: { [weak self] connection in
                if case .failed = connection {
                    self?.resolveRemoteEnd(id)
                    self?.renewOpenerConnection(id)
                }
                self?.companionStreamChanged(connection, forSession: id)
                self?.library.store(forSession: id)?.setRemoteConnection(connection, forSession: id)
                self?.library.store(forSession: id)?.setRemoteStreamPaused(connection.pausesStream, forSession: id)
                if connection != .connecting { self?.settleWaitingPanes(of: id) }
            },
            context: { [weak self] context in
                self?.library.store(forSession: id)?.applyRemoteContext(context, forSession: id)
            },
            name: { [weak self] name in self?.library.store(forSession: id)?.applyRemoteName(name, forSession: id) },
            info: { [weak self] info in self?.library.store(forSession: id)?.applyRemoteInfo(info, forSession: id) },
            mode: { [weak self] mode in self?.library.store(forSession: id)?.setRemoteMode(mode, forSession: id) },
            askRequest: { [weak self] ask in self?.showReplicaAsk(ask, forSession: id) ?? false },
            askDismiss: { [weak self] ref in self?.library.store(forSession: id)?.dismissReplicaAsk(ref, forSession: id) },
            pickRequest: { [weak self] pick in self?.showReplicaPick(pick, forSession: id) ?? false },
            pickDismiss: { ref in SessionPickBook.shared.dismissReplica(ref, session: id) },
            overlayRequest: { [weak self] overlay in self?.showReplicaOverlay(overlay, forSession: id) ?? false },
            overlayClose: { [weak self] change in
                self?.library.store(forSession: id)?.closeReplicaOverlay(change.job, forSession: id)
            },
            overlayResize: { [weak self] change in
                self?.library.store(forSession: id)?.resizeReplicaOverlay(change, forSession: id)
            },
            panelRequest: { [weak self] panel in self?.showReplicaPanel(panel, forSession: id) ?? false },
            panelState: { [weak self] update in self?.library.store(forSession: id)?.applyPanelState(update, forSession: id) },
            sound: { [weak self] sound in self?.playRemoteSound(sound, forSession: id) },
            layout: { [weak self] layout in
                guard let self, let store = library.store(forSession: id) else { return }
                applyOriginLayout(layout, to: id, in: store)
            },
            pageRequest: { [weak self] page in
                guard let self else { return "no such session" }
                return showReplicaPage(page, forSession: id)
            },
            pageClose: { [weak self] change in self?.closeOriginPage(change, forSession: id) },
            pageCommand: { [weak self] command in self?.applyReplicaPageCommand(command, forSession: id) },
            respawns: { [weak self] respawns, seed in self?.applyRemoteRespawns(respawns, seed: seed, forSession: id) },
            linkRefused: { [weak self] reason in self?.refuseRemoteLinkClick(reason, session: id) },
            linkClickRefused: { [weak self] click in self?.remoteOpeners.finish(click) },
            linkSaveRefused: { [weak self] click, reason in self?.refuseSave(click, reason) ?? false },
            linkSnapshot: { [weak self] snapshot in self?.receiveLinkSnapshot(snapshot, forSession: id) },
            message: { [weak self] message in self?.library.store(forSession: id)?.emitRemoteMessage(message, forSession: id) },
            mail: { [weak self] mail in self?.library.store(forSession: id)?.applyRemoteMail(mail, forSession: id) },
            companions: { [weak self] companions in self?.applyOriginCompanions(companions, forSession: id) },
            progress: { [weak self] progress in self?.applyRemoteProgress(progress, forSession: id) },
            jobProgress: { [weak self] progress in self?.applyRemoteJobProgress(progress, forSession: id) },
            leadDevices: { [weak self] devices in
                self?.library.store(forSession: id)?.applyRemoteLeadDevices(devices, forSession: id)
            },
            leads: { [weak self] in
                guard let store = self?.library.store(forSession: id), let session = store.session(withID: id) else { return [] }
                return store.originLeads(of: session)
            },
            viewed: { [weak self] in
                guard let self, let store = library.store(forSession: id), let session = store.session(withID: id) else { return [] }
                let panes = [session.terminalIdentity, session.splitPaneIdentity].compactMap { $0 }
                return store.originPanes(panes.filter { paneViewed(session, pane: $0) }, of: session)
            },
            inUse: { [weak self] in self?.macInUse() },
            ended: { [weak self] in self?.originSessionEnded(id) },
            acked: { [weak self] in self?.resolveRemoteEnd(id) },
            renamed: { [weak self] name in self?.library.store(forSession: id)?.applyAcceptedRename(name, forSession: id) },
            statusSince: { [weak self] stamp in self?.library.store(forSession: id)?.applyRemoteStatusSince(stamp, forSession: id) },
            warn: { reason in
                remoteLogger.warning("presentation stream for \(id, privacy: .public): \(reason, privacy: .public)")
            })
    }

    /// showReplicaAsk shows an ask `id`'s origin handed over in the row's own ask slot. A terminal one waits hidden
    /// until its row is shown. A GUI one is refused for a target not on screen unless `originHoldsWork`, and then
    /// waits like a terminal one, as does an ask for a hidden pane of an `offer.id` origin.
    private func showReplicaAsk(_ ask: PresentationAsk, forSession id: UUID) -> Bool {
        guard let store = library.store(forSession: id) else { return false }
        if ask.style == .gui, !originHoldsWork(forSession: id, in: store) {
            guard let windowID = library.windowID(for: store), guiTargetShown(id, in: store, windowID: windowID) else {
                return false
            }
        }
        let holds = remoteClients[id]?.originSupports(PresentationHub.offerIdentityKind) == true
        return store.presentReplicaAsk(ask, forSession: id, holds: holds) { [weak self] body in self?.remoteClients[id]?.answer(body) }
    }

    /// originHoldsWork is whether session `id`'s origin wants work this Mac cannot show yet held here, not refused.
    func originHoldsWork(forSession id: UUID, in store: AppStore) -> Bool {
        store.session(withID: id)?.remotePresentation?.binding.originHeadless == true
            || remoteClients[id]?.originSupports(PresentationHub.offerIdentityKind) == true
    }

    /// Shows an overlay `id`'s origin handed over, running the job's helper on the origin over ssh.
    private func showReplicaOverlay(_ overlay: PresentationOverlay, forSession id: UUID) -> Bool {
        let pool = catalogPool(forSession: id)
        let path = pool?.lease("job:\(overlay.job)")
        guard let store = library.store(forSession: id), let host = store.session(withID: id)?.remoteHost,
              let argv = try? RemoteSession.runJobCommand(host: host, job: overlay.job, token: overlay.token, controlPath: path) else {
            pool?.release("job:\(overlay.job)")
            return false
        }
        let line = CommandRestore.shellQuotedLine(argv)
        let command = path.map { RemoteSession.waitingForConnection(line, host: host, controlPath: $0) } ?? line
        let shown = store.presentReplicaOverlay(overlay, command: command, forSession: id, closed: replicaOverlayClosed(forSession: id))
        if !shown { pool?.release("job:\(overlay.job)") }
        return shown
    }

    private func showReplicaPanel(_ panel: PresentationSessionPanel, forSession id: UUID) -> Bool {
        library.store(forSession: id)?.presentReplicaPanel(panel, forSession: id, closed: replicaOverlayClosed(forSession: id)) ?? false
    }

    /// replicaOverlayClosed ends any overlay `id`'s origin opened here: a session has one such callback, so a panel's must
    /// also serve a program in a pane.
    private func replicaOverlayClosed(forSession id: UUID) -> @MainActor (String) -> Void {
        let pool = catalogPool(forSession: id)
        return { [weak self] job in
            pool?.release("job:\(job)")
            self?.remoteClients[id]?.answer(.overlayClosed(PresentationOverlayChange(job: job)))
        }
    }

    private func playRemoteSound(_ sound: PresentationSound, forSession id: UUID) {
        guard let store = library.store(forSession: id), let session = store.session(withID: id), !store.snoozeHoldsDelivery(session),
              let name = sound.name ?? settingsModel.settings.blockedStatusSoundName, !name.isEmpty else { return }
        let player = statusSoundPlayer
        // the origin stays silent, so an unavailable sound falls back to the system alert
        Task {
            guard await !player.play(name) else { return }
            remoteLogger.notice("status sound \(name, privacy: .public) from \(id, privacy: .public)'s origin is unknown here, playing the alert")
            await player.play("default")
        }
    }

    func startRemoteTick() {
        guard remoteTick == nil else { return }
        remoteTick = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.tickRemoteOpeners()
                // respawn entries keep it alive so the last row's own prune still runs after that row is gone
                guard !self.remoteClients.isEmpty || !RemoteReconnectBook.shared.isEmpty
                        || !RemoteRespawnBook.shared.entries.isEmpty else {
                    self.remoteTick = nil
                    return
                }
                for client in self.remoteClients.values { client.tick() }
                self.tickReconnects()
                self.tickCompanionFollow()
            }
        }
    }

    /// Shows, updates or removes the HUD mirrored from `id`'s origin. `nil` removes it.
    ///
    /// Only a panel the bridge opened is ever replaced or closed. A program overlay in the slot refuses the
    /// open, and the mirrored panel simply yields to it.
    func showRemoteHud(_ hud: PresentationHud?, forSession id: UUID) {
        guard let store = library.store(forSession: id), let session = store.session(withID: id),
              session.remotePresentation != nil else { return }
        // zero remaining means the origin's panel is already due down; showing it would outlive it
        guard let hud, hud.remaining != 0 else {
            store.closeBridgedHud(forSession: id)
            return
        }
        // this Mac counts down what is left of the origin's interval, not the configured one again
        let spec = HudSpec(message: hud.spec.message, detail: hud.spec.detail, spinner: hud.spec.spinner,
                           backgroundColor: hud.spec.backgroundColor, textColor: hud.spec.textColor,
                           sizePercent: hud.spec.sizePercent, position: hud.spec.position,
                           hideAfter: hud.remaining, markdown: hud.spec.markdown, fontSize: hud.spec.fontSize,
                           sticky: hud.spec.sticky, frame: hud.spec.frame, alignLeading: hud.spec.alignLeading)
        // resolved the same way for an open and an update: `hud.update` accepts a pane the deck does not
        // lay out, which would move a panel already shown session-wide onto a hidden pane and unmount it
        let pane = store.localPane(hud.pane, in: session).flatMap { session.rendersPane($0) ? $0 : nil }
        let placement = ControlHudPlacement(pane: pane)
        let target = id.uuidString
        let bridged = session.hudActive && session.remotePresentation?.hudBridged == true
        // `hud.open` replaces a live HUD, so a panel this Mac's own program put up has to be left alone here; a
        // refusal panel gives way, since nothing would show this HUD again once it hides
        guard bridged || !session.hudActive || showsRemoteLinkRefusal(id) else { return }
        let response = bridged
            ? updateHud(target, window: nil, spec: spec, placement: placement)
            : openRemoteHud(target, spec: spec, placement: placement)
        guard response.ok else {
            remoteLogger.notice("mirrored HUD not shown for \(id, privacy: .public): \(response.error ?? "unknown", privacy: .public)")
            return
        }
        store.markHudBridged(forSession: id)
    }
}
