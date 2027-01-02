import Foundation

/// NotificationOrigin is where an accepted notification came from, which decides whether it travels to viewers.
public enum NotificationOrigin: String, Sendable {
    /// OSC 9/777 from a pane. zmx already carries those bytes to a viewer's own pane, which raises it there.
    case terminal
    /// An explicit control `notify`.
    case control
    /// One a viewer received from its origin. Never relayed onward.
    case mirrored
}

// MARK: - Presentation state for attached viewers

extension AppStore {
    /// The replaceable presentation state a viewer of `id` starts from. Empty for an unknown session.
    public func presentationSnapshot(forSession id: UUID, now: Date = Date()) -> PresentationSnapshot {
        // a session in its undo grace keeps its viewers, so one reconnecting then still gets its state
        guard let session = session(withID: id) ?? pendingCloseSession(withID: id) else {
            return PresentationSnapshot(status: nil, hud: nil)
        }
        return PresentationSnapshot(status: presentationStatus(of: session),
                                    hud: presentationHud(of: session, now: now), context: session.context,
                                    layout: presentationLayout(of: session), info: session.info.map(Self.presentationInfo),
                                    mail: presentationMail(forSession: id),
                                    companions: self.session(withID: id).flatMap(presentationCompanions(of:)),
                                    progress: presentationProgress(of: session, now: now), name: PresentationRename.wireName(session.customName),
                                    statusSince: session.statusSince?.timeIntervalSince1970)
    }

    /// presentationInfo is the wire form of a local info line; the origin mirrors only its own line, never a mirror.
    static func presentationInfo(_ info: SessionInfo) -> PresentationInfo {
        PresentationInfo(source: info.source, markdown: info.markdown, hideAfter: info.hideAfter)
    }

    func presentationLayout(of session: Session) -> PresentationLayout? {
        guard session.remoteHost == nil, session.content != .page else { return nil }
        let panes = [session.paneIdentity] + (session.hasSplit ? [session.splitPaneIdentity].compactMap { $0 } : [])
        let scratch = session.localScratchIdentity
        return PresentationLayout(panes: panes, primary: session.paneIdentity,
                                  axis: session.hasSplit ? session.splitAxis.rawValue : nil, shown: session.isSplit,
                                  scratch: scratch,
                                  scratchShown: scratch != nil && scratchShown(session))
    }

    /// scratchShown says whether `session`'s scratch is up, which agterm-server keeps on the daemon alone.
    func scratchShown(_ session: Session) -> Bool {
        headless ? session.scratchDaemon?.shown == true : session.scratchActive
    }

    func savePaneLayout(_ session: Session) {
        save()
        publishPaneLayout(session)
    }

    /// publishPaneLayout tells the session's viewers its pane arrangement and scratch, which change without a save.
    public func publishPaneLayout(_ session: Session) {
        if let layout = presentationLayout(of: session) {
            presentationHub?.publishLayout(layout, session: session.id)
        }
    }

    /// openHeadlessHud reserves the HUD slot with its spec alone, for a store whose presenter draws and measures the
    /// panel (agterm-server). The tree reports no geometry until the host measures it.
    /// A live HUD is replaced, and a running program refuses, as `openHud`, including one handed to the presenter.
    @discardableResult public func openHeadlessHud(_ sessionID: UUID, spec: HudSpec, paneIdentity: UUID? = nil) -> Bool {
        guard session(withID: sessionID)?.remoteOverlays.slot(nil) == nil else { return false }
        return reserveHud(sessionID, spec: spec, paneIdentity: paneIdentity)
    }

    func reserveHud(_ sessionID: UUID, spec: HudSpec, paneIdentity: UUID?) -> Bool {
        guard let session = session(withID: sessionID), session.content == .terminal else { return false }
        if session.hudActive { closeOverlay(sessionID) }
        guard !session.overlayActive else { return false }
        session.overlayExitCode = nil
        session.remoteOverlays.clearFailure(nil)
        session.overlaySlotGeneration += 1
        session.hudSpec = spec
        session.hudPaneIdentity = paneIdentity
        session.overlayActive = true
        scheduleTreeChanged()
        return true
    }

    /// updateHeadlessHud replaces a headless HUD's spec, keeping the fields the open fixed; false with no HUD up.
    @discardableResult public func updateHeadlessHud(_ sessionID: UUID, spec: HudSpec, paneIdentity: UUID? = nil) -> Bool {
        guard let session = session(withID: sessionID), let live = session.hudSpec, session.hudActive else { return false }
        session.hudSpec = spec.holdingCreationFields(of: live)
        session.hudPaneIdentity = paneIdentity
        return true
    }

    /// Publishes the session's live HUD to attached viewers. Called after the store accepts the change:
    /// a rejected open or update must not reach a viewer as a panel the origin is not showing.
    public func publishHud(forSession id: UUID, expiresAt: Date?, now: Date = Date()) {
        guard let session = session(withID: id), session.hudActive else { return }
        session.hudExpiresAt = expiresAt
        session.hudResizedWidthPercent = nil
        session.hudPublishGeneration += 1
        session.onHudWithdrawn = { [weak self] in
            MainActor.assumeIsolated { self?.presentationHub?.publish(.hud(nil), session: id) }
        }
        presentationHub?.publish(.hud(presentationHud(of: session, now: now)), session: id)
    }

    /// Republishes a published HUD after `overlay.resize` changed its width. The deadline it already has is
    /// kept: a resize does not restart the interval.
    public func publishHudResize(forSession id: UUID, now: Date = Date()) {
        guard let session = session(withID: id), session.onHudWithdrawn != nil else { return }
        session.hudResizedWidthPercent = session.overlaySizePercent
        session.hudPublishGeneration += 1
        presentationHub?.publish(.hud(presentationHud(of: session, now: now)), session: id)
    }

    /// The published HUD as it travels to a viewer, its remaining lifetime sampled at `now`.
    func presentationHud(of session: Session, now: Date) -> PresentationHud? {
        guard session.onHudWithdrawn != nil, let live = session.hudSpec else { return nil }
        var spec = session.effectiveHudSpec ?? live
        // Explicit resizes travel to viewers. A progress reservation belongs to this pane alone.
        if spec.alignLeading {
            spec = spec.withSizePercent(session.hudResizedWidthPercent)
            spec.reservedRows = 0
        }
        return PresentationHud(spec: spec, pane: session.hudPaneIdentity.map(PresentationPane.identity),
                               generation: session.hudPublishGeneration,
                               remaining: session.hudExpiresAt.map { max(0, $0.timeIntervalSince(now)) })
    }

    /// The session's status as it travels to a viewer, nil when idle.
    func presentationStatus(of session: Session) -> PresentationStatus? {
        let indicator = session.agentIndicator
        guard indicator.status != .idle else { return nil }
        return PresentationStatus(status: indicator.status, blink: indicator.blink, color: indicator.color,
                                  shape: indicator.shape,
                                  pane: session.presentationPane(ofStatus: indicator.statusPane),
                                  changedAt: session.statusChangedAt?.timeIntervalSince1970,
                                  autoReset: indicator.autoReset ? true : nil,
                                  activePanes: StatusPane.allCases.filter { session.paneActivity[$0] != nil }
                                      .map { session.presentationPane(ofStatus: $0) },
                                  restored: session.statusRestored ? true : nil,
                                  attentionSince: indicator.status.needsAttention ? session.attentionSince?.timeIntervalSince1970 : nil)
    }

    /// presentStatusSoundRemotely hands a status sound to the viewer leading the status pane when that pane follows
    /// remotely. False when playback must stay on this Mac.
    public func presentStatusSoundRemotely(_ sound: PresentationSound, in session: Session, pane: StatusPane?) -> Bool {
        guard let hub = presentationHub, case .identity(let identity) = session.presentationPane(ofStatus: pane),
              let owner = remoteRecipient(session, paneIdentity: identity, for: .statusSound) else { return false }
        return hub.send(.sound(sound), toOwner: owner)
    }
}

extension Session {
    /// A status owner as the stable identity a viewer can follow across a swap or promotion on either Mac.
    /// An unspecified owner is the primary pane, as `AgentIndicator` treats it, and a swap rewrites it to an
    /// explicit role without publishing, so it has to travel as that identity from the start.
    func presentationPane(ofStatus pane: StatusPane?) -> PresentationPane {
        switch pane {
        case nil, .left: return .identity(paneIdentity)
        case .right: return .identity(splitPaneIdentity ?? paneIdentity)
        case .scratch: return .scratch
        }
    }
}
