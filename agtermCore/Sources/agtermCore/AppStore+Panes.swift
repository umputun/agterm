import Foundation

// MARK: - Split, overlay, and scratch panes

/// Why `openPaneOverlay` refused. Typed rather than a bare `false` so the control arm maps each case to
/// its own error string instead of guessing which rejection fired.
public enum PaneOverlayOpenFailure: Equatable, Sendable {
    case unknownSession
    case alreadyOpen
    case paneNotVisible
}

/// Why `swapPanes` could not exchange a session's two pane roles.
public enum SwapRefusal: Equatable, Sendable {
    case noSession
    case noSplit
    case slotNotRealized
    case roleNotMutable
}

extension AppStore {
    /// Clamp a primary-pane split fraction to `splitRatioMin...splitRatioMax`.
    public static func clampSplitRatio(_ ratio: Double) -> Double {
        min(splitRatioMax, max(splitRatioMin, ratio))
    }

    /// `alreadyFinalized` names a pane whose daemon the CALLER has destroyed, so the teardown does not ask
    /// the finalizer to kill a name that is already gone. Only `zmx kill` passes one.
    func finalizePaneIdentities(_ sessions: [Session], alreadyFinalized: UUID? = nil) {
        let held = heldElsewhere?() ?? HeldElsewhere()
        // before the kill below, so a viewer's `ended` is queued ahead of the attach exit the kill causes
        let ended = sessions.map(\.id).filter { !held.sessions.contains($0) }
        if !ended.isEmpty { endPresentations(of: ended) }
        // every pane, an attached one included: its daemon is not ours to kill, its lead state is
        for session in sessions {
            ([session.paneIdentity] + [session.splitPaneIdentity, session.localScratchIdentity].compactMap { $0 })
                .filter { !held.panes.contains($0) }
                .forEach {
                    ZmxLeadBook.shared.forget(pane: $0)
                    RemoteEndBook.shared.clear(pane: $0)
                    // a reattach reusing the pane id would otherwise inherit the old wait and save its reclaim
                    RemoteReconnectBook.shared.cancel(pane: $0)
                }
        }
        let identities = PaneIdentityInventory.identities(in: sessions)
            .filter { $0 != alreadyFinalized && !held.panes.contains($0) }
        if !identities.isEmpty { paneFinalizer?(identities) }
    }

    /// HeldElsewhere is what the library's other windows hold, open or closed, live or pending undo. An older
    /// build could persist one session, pane identities included, in two windows, and one daemon and one
    /// presentation serve both, so a close here leaves them to the last holder.
    struct HeldElsewhere {
        var panes: Set<UUID> = []
        var sessions: Set<UUID> = []
    }

    /// endPresentations records `ids` as removed for good and ends their viewers' streams with `ended`.
    func endPresentations(of ids: [UUID]) {
        PresentationEnds.shared.record(ids)
        presentationHub?.end(sessions: ids)
    }

    /// Every pane identity of `sessions` leaves mount eligibility. A hidden split's identity is included;
    /// the pacer ignores a key outside its armed order.
    func dropLaunchPanes(_ sessions: [Session]) {
        let identities = PaneIdentityInventory.identities(in: sessions)
        if !identities.isEmpty { launchPaneDrop?(identities) }
    }

    /// Toggles the one-level split. With no axis this is the legacy preserve-axis hide/show operation. With
    /// an axis it is the axis-specific UI command: the same shown axis hides, another shown axis transposes,
    /// and a hidden or absent split is shown in the requested arrangement.
    public func toggleSplit(_ sessionID: UUID, axis: SplitAxis? = nil, focusesNewSplit: Bool = true) {
        guard let session = session(withID: sessionID) else { return }
        let show: Bool
        if let axis {
            show = !session.isSplit || session.splitAxis != axis
            if show { session.splitAxis = axis }
        } else {
            show = !session.isSplit
        }
        setSplitVisibility(session, shown: show, focusesNewSplit: focusesNewSplit)
    }

    /// Idempotently shows or hides a split, optionally selecting its arrangement when showing. Hiding never
    /// changes the stored axis, so generic hide/show and a later same-axis command preserve the layout.
    /// It records no pane choice: another host's layout comes through here too, so a user's hide records its own.
    /// `focusesNewSplit` false keeps a new split's primary focused, for a split another Mac asked for.
    public func setSplitVisibility(_ sessionID: UUID, shown: Bool, axis: SplitAxis? = nil, focusesNewSplit: Bool = true) {
        guard let session = session(withID: sessionID) else { return }
        if shown, let axis { session.splitAxis = axis }
        setSplitVisibility(session, shown: shown, focusesNewSplit: focusesNewSplit)
    }

    private func setSplitVisibility(_ session: Session, shown: Bool, focusesNewSplit: Bool = true) {
        let wasShown = session.isSplit
        // hiding a shown split unmounts its right host, so the pacer must stop expecting that key
        if !shown, session.isSplit, let split = session.splitPaneIdentity { launchPaneDrop?([split]) }
        session.isSplit = shown
        // a NEW split focuses the new (right) pane; RE-showing a hidden one keeps the pane focused before
        // hiding, so a hide/show round-trip (the tmux-style zoom script) doesn't jerk focus right. hiding
        // leaves `hasSplit`/`splitFocused` set — indicators persist, the focused pane shows maximized — and
        // only `closeSplit` clears them.
        if session.isSplit {
            let isNewSplit = !session.hasSplit
            session.hasSplit = true
            if isNewSplit {
                // Every split-creating path must mint this identity before exposing the pane.
                session.splitPaneIdentity = UUID()
                session.splitFocused = focusesNewSplit
            }
        }
        // hiding the split un-renders a pane, so an overlay opened on it that has not realized yet would sit
        // active with no surface and no program forever.
        dropUnrealizedPaneOverlays(of: session)
        if wasShown != shown { emitPaneVisibility(.paneSplit, session: session, shown: shown) }
        savePaneLayout(session)
    }

    /// Sets a session's split-divider primary-pane fraction, clamped and persisted; returns the applied
    /// fraction, nil for an unknown id. Moving the LIVE divider is the caller's job (`session.resize` posts
    /// `.agtermApplySplitRatio` to the pane view): control-native, no GUI path through `AppActions`.
    @discardableResult
    public func applySplitRatio(_ ratio: Double, forSession id: UUID) -> Double? {
        guard let session = session(withID: id) else { return nil }
        let applied = AppStore.clampSplitRatio(ratio)
        session.splitRatio = applied
        save()
        return applied
    }

    /// Exchanges two role-mutable pane slots and every pane-owned field. Layout stays fixed; focus follows the
    /// terminal.
    @discardableResult
    public func swapPanes(_ sessionID: UUID, allowingUnrealized: Bool = false) -> SwapRefusal? {
        guard let session = session(withID: sessionID) else { return .noSession }
        guard session.hasSplit else { return .noSplit }
        // a catalog row follows a swap its server already made, so a pane whose attach is still starting moves
        // as a slot, and only the surfaces that exist take their new role
        if allowingUnrealized {
            (session.surface as? any PaneRoleMutableSurface)?.setPaneRole(.split)
            (session.splitSurface as? any PaneRoleMutableSurface)?.setPaneRole(.primary)
        } else if !headless {
            // a headless store's panes are daemons with no surface, so only the model fields move
            guard let primarySurface = session.surface, let splitSurface = session.splitSurface else {
                return .slotNotRealized
            }
            guard let primaryRole = primarySurface as? any PaneRoleMutableSurface,
                  let splitRole = splitSurface as? any PaneRoleMutableSurface else {
                return .roleNotMutable
            }
            primaryRole.setPaneRole(.split)
            splitRole.setPaneRole(.primary)
        }

        let primaryCwd = session.currentCwd ?? session.initialCwd
        let splitCwd = session.splitCwd ?? session.initialSplitCwd ?? primaryCwd
        (session.surface, session.splitSurface) = (session.splitSurface, session.surface)
        if let splitPaneIdentity = session.splitPaneIdentity {
            session.splitPaneIdentity = session.paneIdentity
            session.paneIdentity = splitPaneIdentity
        }
        session.currentCwd = splitCwd
        session.splitCwd = primaryCwd
        session.initialSplitCwd = primaryCwd
        (session.oscTitle, session.splitTitle) = (session.splitTitle, session.oscTitle)
        let sampled = session.sampledDirectories
        (session.foregroundCommand, session.splitForegroundCommand) =
            (session.splitForegroundCommand, session.foregroundCommand)
        (session.sampledDirectories[.left], session.sampledDirectories[.right]) = (sampled[.right], sampled[.left])
        (session.restoreCommand, session.splitRestoreCommand) =
            (session.splitRestoreCommand, session.restoreCommand)
        (session.pendingRestoreCommand, session.pendingSplitRestoreCommand) =
            (session.pendingSplitRestoreCommand, session.pendingRestoreCommand)
        (session.pendingForegroundCommand, session.pendingSplitForegroundCommand) =
            (session.pendingSplitForegroundCommand, session.pendingForegroundCommand)
        (session.initialCommand, session.splitInitialCommand) =
            (session.splitInitialCommand, session.initialCommand)
        (session.commandWait, session.splitCommandWait) = (session.splitCommandWait, session.commandWait)
        (session.leftOverlay, session.rightOverlay) = (session.rightOverlay, session.leftOverlay)
        (session.leftOverlaySurface, session.rightOverlaySurface) =
            (session.rightOverlaySurface, session.leftOverlaySurface)
        (session.leftOverlayExitCode, session.rightOverlayExitCode) =
            (session.rightOverlayExitCode, session.leftOverlayExitCode)
        session.remoteOverlays.swapPanes()
        if holdsPaneOverlay(session) { scheduleTreeChanged() }
        // rendered text files are keyed by pane identity, which swapped above, so they follow without a move
        (session.paneBackgrounds.left, session.paneBackgrounds.right) =
            (session.paneBackgrounds.right, session.paneBackgrounds.left)

        (session.paneActivity[.left], session.paneActivity[.right]) = (session.paneActivity[.right], session.paneActivity[.left])
        var indicator = session.reportedIndicator
        if indicator.status == .idle {
            indicator.statusPane = nil
        } else if session.remotePresentation?.statusOwnerUnknown != true {
            switch indicator.statusPane {
            case nil, .left: indicator.statusPane = .right
            case .right: indicator.statusPane = .left
            case .scratch: break
            }
        }
        session.reportedIndicator = indicator
        // PaneHostIdentity observes this because surface slots are ignored; keep the swap toggle unconditional
        // so a zoom host re-evaluates and sees its new occupant token.
        session.splitFocused.toggle()
        savePaneLayout(session)
        return nil
    }

    /// dropScratchDaemon forgets the server scratch of `sessionID`, whose daemon ended or is being replaced, with the
    /// state its pane owned, as `closeScratch` does for a surface.
    public func dropScratchDaemon(_ sessionID: UUID) {
        guard let session = session(withID: sessionID), let scratch = session.scratchDaemon else { return }
        releaseScratchOwnedState(of: session, token: scratch.identity.uuidString)
        session.scratchDaemon = nil
        publishPaneLayout(session)
    }

    /// releaseScratchOwnedState drops what a departing scratch owned: a `.scratch`-tagged block (a main/split tag
    /// survives), its background label, since a respawn runs another program, its mailbox, and its directory.
    func releaseScratchOwnedState(of session: Session, token: String) {
        clearPaneStatus(.scratch, of: session)
        dropPaneBackground(.scratch, of: session)
        disposeMailbox(token: token)
        clearProgress(token: token, reason: .closed)
        session.scratchCwd = nil
    }

    /// clearPaneOwnedState drops what the program in `pane` owned when its shell is replaced in place: its
    /// status, a HUD, ask or pane overlay anchored to it, and its captured command, saved at once when there was one.
    /// The pane, its identity and its persisted pins stay.
    public func clearPaneOwnedState(_ sessionID: UUID, pane: StatusPane) {
        guard let session = session(withID: sessionID), pane != .scratch else { return }
        let identity = pane == .left ? session.paneIdentity : session.splitPaneIdentity
        if let identity, session.hudPaneIdentity == identity { closeHud(sessionID) }
        if let identity, session.askPaneIdentity == identity { session.cancelPendingAsk() }
        if let identity { heldQuestions?.handBack(pane: identity) }
        let slot: OverlayPane = pane == .left ? .left : .right
        if session.paneOverlay(slot)?.html?.source.reviewID == nil { closePaneOverlay(sessionID, pane: slot) }
        // one handed to another Mac lives in the remote slot only, and the pane's kill does not end its job
        if !session.holdsReview(slot) { closeRemoteOverlay(sessionID, pane: slot) }
        clearPaneStatus(pane, of: session)
        if let token = session.progressToken(of: pane == .left ? .primary : .split) {
            clearProgress(token: token, reason: .replaced)
        }
        // saved at once: an idle shell in the new program's place gives the next sample nothing to write
        if session.recordForegroundSample(nil, pane: pane) { save() }
    }

    // drops a departing pane's override and its text file; call it before the identity naming the file goes.
    private func dropPaneBackground(_ pane: StatusPane, of session: Session) {
        if session.paneBackgrounds[pane]?.kind == .text, let key = session.backgroundFileKey(for: pane) {
            WatermarkStorage.removeRenderedText(sessionID: session.id, paneKey: key)
        }
        session.paneBackgrounds[pane] = nil
    }

    /// Closes the split pane: hides it AND tears down its surface, so a later split starts a fresh shell.
    /// Resets `splitFocused`, else it points the collapsed view at the gone pane.
    public func closeSplit(_ sessionID: UUID, alreadyFinalized: UUID? = nil) {
        guard let session = session(withID: sessionID) else { return }
        if let splitIdentity = session.splitPaneIdentity,
           session.hudPaneIdentity == splitIdentity { closeHud(sessionID) }
        if let splitIdentity = session.splitPaneIdentity,
           session.askPaneIdentity == splitIdentity { session.cancelPendingAsk() }
        if let splitIdentity = session.splitPaneIdentity { heldQuestions?.handBack(pane: splitIdentity) }
        if let splitIdentity = session.splitPaneIdentity { cancelReviews(ofPanes: [splitIdentity], in: session) }
        // through the ownership projection, not the raw identity: a remote split's daemon is on another
        // machine and this finalizer only ever kills local ones
        let splitHeldElsewhere = session.splitPaneIdentity.map { heldElsewhere?().panes.contains($0) ?? false } ?? false
        if let splitPaneIdentity = session.splitPaneIdentity, splitPaneIdentity != alreadyFinalized, !splitHeldElsewhere,
           session.locallyManagedPaneIdentities.contains(splitPaneIdentity) {
            paneFinalizer?([splitPaneIdentity])
        }
        if let split = session.splitPaneIdentity {
            launchPaneDrop?([split])
            if !splitHeldElsewhere {
                ZmxLeadBook.shared.forget(pane: split)
                RemoteEndBook.shared.clear(pane: split)
                disposeMailboxes([split])
            }
            session.daemonBackedPanes.remove(split)
        }
        let wasShown = session.isSplit
        session.isSplit = false
        session.hasSplit = false
        session.splitFocused = false
        session.dropPaneChoice()
        if let token = session.progressToken(of: .split) { clearProgress(token: token, reason: .closed) }
        // a search bar pinned to the torn-down split surface would stay stuck (the weak `searchSurface`
        // zeroes but `searchActive` stays true); one on the surviving pane stays.
        if session.searchSurface == nil || session.searchSurface === session.splitSurface { session.clearSearch() }
        session.splitSurface?.teardown()
        session.splitSurface = nil
        if session.paneOverlay(.right) != nil { scheduleTreeChanged() }
        forgetSplit(of: session)
        // the departing right pane owned any `.right`-tagged block, which no survivor can keystroke-clear.
        clearPaneStatus(.right, of: session)
        if wasShown { emitPaneVisibility(.paneSplit, session: session, shown: false) }
        savePaneLayout(session)
    }

    /// The primary pane's shell exited: a live split is PROMOTED into the primary slot and the session
    /// survives as a single pane, otherwise the session closes. The survivor MOVES from `splitSurface` into
    /// `surface` (cwd, title and foreground command migrate too, and `promoteToPrimaryPane` turns off its
    /// split-role reporting so future pwd/title reports write to the main fields), leaving
    /// `splitSurface == nil`, `hasSplit == false`, `splitFocused == false` — so the promoted pane is
    /// addressable as the MAIN/left pane everywhere: `session.type`/`session.text --pane left` (and omitted)
    /// reach it, `{AGT_PANE}` reports `left`, and a later `session.split` opens a fresh RIGHT pane instead of
    /// displacing it. Called by the primary surface's `onExit`. A Live split with no surface moves the same way,
    /// and the primary factory may create the survivor's view.
    /// A local parent with companions respawns when its last pane exits.
    @discardableResult
    public func closePrimaryPane(_ sessionID: UUID, alreadyFinalized: UUID? = nil, now: Date = Date()) -> PrimaryPaneExit {
        guard let session = session(withID: sessionID) else { return .closed }
        let survivor = session.splitSurface
        guard hasLiveSplit(session, survivor: survivor) else {
            if respawnsOnLastPaneExit(session, now: now) {
                respawnPrimaryPane(session, now: now)
                return .respawned
            }
            closeLastPaneRow(sessionID, alreadyFinalized: alreadyFinalized)
            return .closed
        }
        promoteSplit(session)
        return .promoted
    }

    /// promoteSplit moves the split pane into the primary slot and leaves the session a single pane, the
    /// survivor's surface, identity, command and metadata included. The surface may not exist yet: a catalog
    /// row promotes a pane its server already promoted, whose attach may still be starting.
    func promoteSplit(_ session: Session) {
        let survivor = session.splitSurface
        defer { savePaneLayout(session) }
        if session.hudPaneIdentity == session.paneIdentity { closeHud(session.id) }
        if session.askPaneIdentity == session.paneIdentity { session.cancelPendingAsk() }
        heldQuestions?.handBack(pane: session.paneIdentity)
        cancelReviews(ofPanes: [session.paneIdentity], in: session)
        let priorPrimary = session.surface // the exiting pane, torn down below; scopes the search reset
        if let token = session.progressToken(of: .primary) { clearProgress(token: token, reason: .closed) }
        priorPrimary?.teardown()
        survivor?.promoteToPrimaryPane()
        session.surface = survivor
        session.splitSurface = nil
        session.daemonBackedPanes.remove(session.paneIdentity)
        if heldElsewhere?().panes.contains(session.paneIdentity) != true {
            ZmxLeadBook.shared.forget(pane: session.paneIdentity)
            RemoteEndBook.shared.clear(pane: session.paneIdentity)
            disposeMailboxes([session.paneIdentity])
        }
        // the survivor's override moves left with it; its text file is keyed by the identity promoted below
        dropPaneBackground(.left, of: session)
        (session.paneBackgrounds.left, session.paneBackgrounds.right) = (session.paneBackgrounds.right, nil)
        session.paneIdentity = session.splitPaneIdentity ?? UUID()
        session.splitPaneIdentity = nil
        let wasShown = session.isSplit
        session.isSplit = false
        session.hasSplit = false
        session.splitFocused = false
        session.dropPaneChoice()
        session.splitAxis = .leftRight
        session.splitRatio = nil // promoted to a single pane; a later split should open even, not stale
        // creation identity follows the surviving pane, replacing the exited primary's command outright.
        session.initialCommand = session.splitInitialCommand
        session.commandWait = session.splitCommandWait
        // migrate the split's metadata up, then clear the split fields so nothing describes a gone pane. cwd
        // prefers the split's live PWD, then `initialSplitCwd` (a restored split whose shell hasn't emitted
        // OSC yet), falling back to the exited primary's only when the split has none. title is replaced
        // OUTRIGHT (nil clears it) so the dead primary's can't linger, likewise foregroundCommand.
        session.currentCwd = session.splitCwd ?? session.initialSplitCwd ?? session.currentCwd
        session.oscTitle = session.splitTitle
        let sampledDirectory = session.sampledDirectories[.right]
        session.foregroundCommand = session.splitForegroundCommand
        session.sampledDirectories[.left] = sampledDirectory
        // the restore-command override follows the survivor, BOTH halves: the persisted pin (so the next
        // launch restores the promoted pane's command, not the dead primary's) and the payload still armed
        // for this launch (so a surface built after promotion still runs it).
        session.restoreCommand = session.splitRestoreCommand
        session.pendingRestoreCommand = session.pendingSplitRestoreCommand
        session.pendingForegroundCommand = session.pendingSplitForegroundCommand
        session.pendingSplitForegroundCommand = nil
        // with no survivor surface the primary factory attaches the pane, and starts it here if its daemon is gone
        if survivor == nil, session.remoteHost == nil, let cwd = session.currentCwd { session.initialCwd = cwd }
        session.splitCwd = nil
        session.splitTitle = nil
        session.initialSplitCwd = nil
        session.splitForegroundCommand = nil
        session.splitRestoreCommand = nil
        session.pendingSplitRestoreCommand = nil
        session.splitInitialCommand = nil
        session.splitCommandWait = false
        // the pane overlays follow their panes: the exiting primary's dies with it, the survivor's moves into
        // the left slot WITH its exit code, so `session.overlay.result --pane left` still answers afterwards.
        // a torn-down left overlay and a right one changing role both move the tree's pane slots
        if holdsPaneOverlay(session) { scheduleTreeChanged() }
        if let page = session.paneOverlay(.left)?.html { dropPageCandidate(page.id.uuidString, in: session) }
        clearProgress(of: session.leftOverlaySurface, reason: .closed)
        session.teardownPaneOverlay(.left)
        session.promotePaneOverlay()
        dropRemoteOverlay(.left, of: session)
        session.remoteOverlays.promoteRight()
        // reset search only if the torn-down primary owned the bar (or the weak ref already dangled), so a
        // search owned by the SURVIVING pane stays valid across promotion — `closeScratch`'s identity guard.
        if session.searchSurface == nil || session.searchSurface === priorPrimary {
            session.clearSearch()
        }
        // the exited primary owned any `.left`/nil tag, which dies with it; a `.right` tag belonged to the
        // survivor and FOLLOWS it, re-tagged `.left` so `tree` (now `split:false`) and the survivor's
        // `.left`-role keystroke-clear agree instead of contradicting. `.scratch` is untouched.
        session.paneActivity[.left] = session.paneActivity.removeValue(forKey: .right)
        if session.reportedIndicator.status != .idle, session.remotePresentation?.statusOwnerUnknown != true {
            switch session.reportedIndicator.statusPane ?? .left {
            case .left: showRemainingActivity(of: session)
            case .right:
                var promoted = session.reportedIndicator
                promoted.statusPane = .left
                if promoted.status == .completed {
                    // the same turn in the same daemon: a write would restamp it, rebind it and run its hooks again
                    session.reportedIndicator = promoted
                    publishStatus(of: session)
                } else {
                    // a re-tag, not a write: the setter would take a mirrored glyph away from the bridge
                    let bridged = session.remotePresentation?.statusBridged ?? false
                    setAgentIndicator(promoted, forSession: session.id)
                    session.remotePresentation?.statusBridged = bridged
                }
            case .scratch: break
            }
        }
        if wasShown { emitPaneVisibility(.paneSplit, session: session, shown: false) }
        onSplitPromoted?(session.id)
    }

    /// hasLiveSplit is whether a split pane is still running to take the primary slot: its surface on the Mac, or with
    /// none a Live split whose socket is not known gone; its daemon on a headless store, where a split identity is
    /// minted before any daemon is provisioned for it.
    private func hasLiveSplit(_ session: Session, survivor: (any TerminalSurface)?) -> Bool {
        // a hidden split the origin added has no surface until shown, and still runs there
        guard headless else {
            guard survivor == nil, let split = session.splitPaneIdentity else { return survivor != nil }
            // a split hidden since a Live launch has no surface either; only its socket gone proves it ended
            guard let state = session.remotePresentation else {
                return session.locallyManagedPaneIdentities.contains(split) && daemonProbe.map { $0(split) != .absent } == true
            }
            return !state.binding.catalogOwned && state.binding.remotePane(forLocal: split) != nil
        }
        return session.splitPaneIdentity.map(session.daemonBackedPanes.contains) ?? false
    }

    /// markSessionEnded keeps a headless session whose last live pane's daemon was lost, rather than closing it:
    /// the row stays as ended until `session.close` removes it.
    public func markSessionEnded(_ sessionID: UUID) {
        guard let session = session(withID: sessionID), !session.ended else { return }
        session.ended = true
        clearPaneProgress(of: session, reason: .exited)
        disposeMailboxes([session.paneIdentity] + [session.splitPaneIdentity].compactMap { $0 })
        session.daemonBackedPanes.removeAll()
        scheduleTreeChanged()
        save()
    }

    /// resumeEndedSession returns an ended headless session to the live rows once its primary pane runs again.
    public func resumeEndedSession(_ sessionID: UUID) {
        guard let session = session(withID: sessionID), session.ended else { return }
        session.ended = false
        scheduleTreeChanged()
        save()
    }

    // `restore.capture` can fill the capture slot mid-run, so the captured command goes too
    func forgetSplit(of session: Session) {
        dropPaneBackground(.right, of: session)
        session.splitPaneIdentity = nil
        session.splitCwd = nil
        session.initialSplitCwd = nil
        session.splitTitle = nil
        session.splitAxis = .leftRight
        session.splitRatio = nil
        session.splitRestoreCommand = nil
        session.pendingSplitRestoreCommand = nil
        session.splitForegroundCommand = nil
        session.pendingSplitForegroundCommand = nil
        session.splitInitialCommand = nil
        session.splitCommandWait = false
        clearProgress(of: session.rightOverlaySurface, reason: .closed)
        session.teardownPaneOverlay(.right)
        dropRemoteOverlay(.right, of: session)
    }

    /// The split pane's shell exited: collapses to the primary (`closeSplit`) ONLY when a genuine two-pane
    /// split is live, BOTH `surface` and `splitSurface` set. Otherwise this was the session's last pane —
    /// promoted into the primary slot (`splitSurface == nil`) while keeping the split pane's `onExit`, so its
    /// exit routes here — and closing rather than collapsing a gone split is what avoids a zombie session.
    /// The `surface == nil` half of the guard is defensive: `closePrimaryPane` always promotes the survivor
    /// INTO `surface`. Called by the split surface's `onExit`.
    public func closeSplitPane(_ sessionID: UUID, alreadyFinalized: UUID? = nil, now: Date = Date()) {
        guard let session = session(withID: sessionID) else { return }
        // headless: the exiting split's own daemon may already be unmarked, so only the primary's counts
        let bothLive = headless
            ? session.splitPaneIdentity != nil && session.daemonBackedPanes.contains(session.paneIdentity)
            : session.surface != nil && session.splitSurface != nil
        guard bothLive else {
            if respawnsOnLastPaneExit(session, now: now) {
                respawnPrimaryPane(session, now: now)
                return
            }
            closeLastPaneRow(sessionID, alreadyFinalized: alreadyFinalized)
            return
        }
        closeSplit(sessionID, alreadyFinalized: alreadyFinalized)
    }

    /// closePane ends the pane `identity` whichever slot it holds, the other pane then being the session's only one. False,
    /// with nothing closed, unless `identity` is one of two panes: the last pane is never closed here.
    public func closePane(_ sessionID: UUID, identity: UUID) -> Bool {
        guard let session = session(withID: sessionID), session.hasSplit else { return false }
        if session.splitPaneIdentity == identity {
            closeSplit(sessionID)
            return true
        }
        guard session.paneIdentity == identity, hasLiveSplit(session, survivor: session.splitSurface) else { return false }
        // promotion follows an exit, so a pane that still runs is ended first
        if heldElsewhere?().panes.contains(identity) != true, session.locallyManagedPaneIdentities.contains(identity) {
            paneFinalizer?([identity])
        }
        launchPaneDrop?([identity])
        promoteSplit(session)
        return true
    }

    /// closePaneRefusal is what every host answers when `closePane` closed nothing.
    public static func closePaneRefusal(_ paneID: String) -> String {
        "pane \(paneID) is not one of two open panes of the session; nothing was closed"
    }

    /// closeLastPaneRow closes a row whose last pane went. A row its origin ended closes alone, as at relaunch, its
    /// companions moving up: each has its own origin session and ends on its own.
    private func closeLastPaneRow(_ sessionID: UUID, alreadyFinalized: UUID?) {
        guard session(withID: sessionID)?.remotePresentation?.originEnded == true else {
            closeSession(sessionID, alreadyFinalized: alreadyFinalized)
            return
        }
        _ = closeExactly([sessionID])
    }

    /// Opens an ephemeral overlay terminal on a session running `command` (e.g. a TUI). The surface is
    /// created lazily by the detail pane and runs the command as its process; `closeOverlay` tears it down
    /// when the program exits. False for an unknown session or one already showing a caller's PROGRAM — a
    /// HUD instead yields the slot, since it is a message about work in flight and nothing is lost by
    /// replacing it. NOT persisted.
    /// - `sizePercent` (clamped to 1...100) requests a *floating* overlay: an opaque framed panel at that
    ///   percent of the pane with the session visible behind it; nil gives the full-pane overlay that hides it.
    /// - `points` overrides that percent per axis; ignored without one.
    /// - `backgroundColor` (`#rrggbb`) gives the overlay pane its own solid background, independent of the
    ///   session's; nil leaves the default theme background. Read by the overlay factory at creation.
    @discardableResult public func openOverlay(_ sessionID: UUID, command: String, cwd: String? = nil,
                                               wait: Bool = false, sizePercent: Int? = nil,
                                               points: OverlayPointSize = OverlayPointSize(),
                                               backgroundColor: String? = nil) -> Bool {
        guard let session = session(withID: sessionID) else { return false }
        if session.hudActive { closeOverlay(sessionID) }
        guard !session.overlayActive else { return false }
        session.overlaySlotGeneration += 1
        session.overlayCommand = command
        session.overlayCwd = cwd
        session.overlayWait = wait
        session.overlayExitCode = nil
        session.remoteOverlays.clearFailure(nil)
        session.overlaySizePercent = sizePercent.map { min(100, max(1, $0)) }
        session.overlayPoints = sizePercent == nil ? OverlayPointSize() : points
        session.overlayBackgroundColor = backgroundColor
        session.overlayActive = true
        scheduleTreeChanged()
        return true
    }

    /// Resizes an already-open overlay in place: `sizePercent` (clamped to 1...100) switches it to floating,
    /// nil to the translucent full-pane overlay, as in `openOverlay`. The surface stays mounted (the detail
    /// pane hosts both variants), so only the layout re-flows and the program never re-spawns. False with no
    /// open overlay. A HUD in the slot takes the `HudLayout.clampSizePercent(_:for:)` bound instead, so no
    /// resize path can grow a message until it covers the session it is about, and the percent reaches its
    /// WIDTH alone. That width is recorded as forced, so it holds through later remeasures until the next
    /// open or update; the caller owes the panel a `remeasureHud` for the height the new width needs.
    /// `points` replaces the panel's point overrides whole, so an axis it omits goes back to the percent; a
    /// full resize clears them. A HUD takes none.
    @discardableResult public func resizeOverlay(_ sessionID: UUID, sizePercent: Int?,
                                                 points: OverlayPointSize = OverlayPointSize()) -> Bool {
        guard let session = session(withID: sessionID), session.overlayActive else { return false }
        // a page companion's page is the row, so it stays full size
        guard session.content == .terminal || sizePercent == nil else { return false }
        guard let spec = session.hudSpec, session.hudActive else {
            session.overlaySizePercent = sizePercent.map { min(100, max(1, $0)) }
            session.overlayPoints = sizePercent == nil ? OverlayPointSize() : points
            session.htmlOverlay?.isResized = true
            keepReviewSize(of: session)
            return true
        }
        session.overlaySizePercent = sizePercent.map { HudLayout.clampSizePercent($0, for: spec) }
        session.hudResizedWidthPercent = session.overlaySizePercent
        return true
    }

    /// Apply both dimensions together. Only an explicit overlay resize overrides the spec's width.
    @discardableResult public func setHudSize(_ sessionID: UUID, size: HudPanelSize,
                                              forcedWidthPercent: Int?) -> Bool {
        guard let session = session(withID: sessionID), let spec = session.hudSpec, session.hudActive else {
            return false
        }
        session.overlaySizePercent = HudLayout.clampSizePercent(size.widthPercent, for: spec)
        session.hudHeightPercent = size.heightPercent
        session.hudHeightPoints = size.heightPoints
        session.hudResizedWidthPercent = forcedWidthPercent
        return true
    }

    /// Measures the live HUD again for `pane` and stores the result: wrap, rows, width and height together,
    /// at the forced width when one is in force. Everything else about the panel is left alone — spec, pane
    /// scope, slot generation, auto-hide — which is what separates this from an update.
    @discardableResult public func remeasureHud(_ sessionID: UUID, pane: PaneMetrics) -> Bool {
        guard let session = session(withID: sessionID), let spec = session.effectiveHudSpec,
              session.hudActive else { return false }
        return setHudSize(sessionID, size: HudLayout.panelSize(for: spec, pane: pane),
                          forcedWidthPercent: session.hudResizedWidthPercent)
    }

    /// Records the overlay program's exit status (parsed app-side from the wrapper's temp file at surface
    /// teardown) so `session.overlay.result` can report it after the overlay closes. No-op for an unknown id.
    public func recordOverlayExit(_ sessionID: UUID, code: Int) {
        session(withID: sessionID)?.overlayExitCode = code
    }

    /// Closes the overlay terminal: hides it AND tears down its surface — unlike the split it is ephemeral,
    /// never kept alive. Used on explicit close and when the program exits. No-op (false) with no overlay.
    @discardableResult public func closeOverlay(_ sessionID: UUID) -> Bool {
        guard let session = session(withID: sessionID), session.overlayActive else { return false }
        // a page companion is its page: every way the page closes ends the row, which releases the page once
        if session.content == .page, session.htmlOverlay != nil {
            closeSession(sessionID)
            return true
        }
        if let review = session.htmlOverlay?.source.reviewID, ReviewRegistry.shared.entry(review)?.visit != nil {
            bringHome(review)
            return true
        }
        releaseOverlay(of: session)
        return true
    }

    /// releaseOverlay empties the session-wide slot of `session`, which a session inside its undo time still has.
    func releaseOverlay(of session: Session) {
        if let page = session.htmlOverlay { dropPageCandidate(page.id.uuidString, in: session) }
        let replica = session.overlayReplica
        session.overlayReplica = nil
        session.overlayActive = false
        session.overlayHidden = false
        session.forgetSessionCoverHolds()
        clearProgress(of: session.overlaySurface, reason: .closed)
        session.overlaySurface?.teardown()
        session.overlaySurface = nil
        let page = session.htmlOverlay
        HtmlOverlayReleases.shared.release(page)
        session.htmlOverlay = nil
        session.overlayCommand = nil
        session.overlayCwd = nil
        session.overlayWait = false
        session.overlaySizePercent = nil
        session.overlayPoints = OverlayPointSize()
        session.overlayBackgroundColor = nil
        session.discardHudBody()
        if let replica { session.onReplicaOverlayClosed?(replica.job) }
        if let review = page?.source.reviewID { forgetReview(review, in: session) }
        placeWaitingReviews(of: session)
        scheduleTreeChanged()
    }

    /// Reserve the same passive slot as the headless presenter, with local sizing and font metrics.
    @discardableResult public func openHud(_ sessionID: UUID, spec: HudSpec,
                                           size: HudPanelSize, paneIdentity: UUID? = nil,
                                           fontSize: Double? = nil) -> Bool {
        guard reserveHud(sessionID, spec: spec, paneIdentity: paneIdentity),
              let session = session(withID: sessionID) else { return false }
        session.overlaySizePercent = HudLayout.clampSizePercent(size.widthPercent, for: spec)
        session.overlayBackgroundColor = spec.backgroundColor
        session.hudHeightPercent = size.heightPercent
        session.hudHeightPoints = size.heightPoints
        session.hudResizedWidthPercent = nil
        session.hudFontSize = fontSize
        return true
    }

    /// Update the observed spec without replacing the panel or changing its generation.
    @discardableResult public func updateHud(_ sessionID: UUID, spec: HudSpec, size: HudPanelSize,
                                             paneIdentity: UUID? = nil) -> Bool {
        guard let session = session(withID: sessionID), let live = session.hudSpec,
              session.hudActive else { return false }
        session.hudSpec = spec.holdingCreationFields(of: live)
        session.hudPaneIdentity = paneIdentity
        return setHudSize(sessionID, size: size, forcedWidthPercent: nil)
    }

    /// Closes a HUD through the ordinary overlay teardown. Refused when the slot holds a caller's PROGRAM,
    /// so `session.hud.close` can never kill a running overlay. False with no HUD up.
    @discardableResult public func closeHud(_ sessionID: UUID) -> Bool {
        guard let session = session(withID: sessionID), session.hudActive else { return false }
        return closeOverlay(sessionID)
    }

    /// Whether either pane holds an overlay, local or handed to a viewer: what a swap or a promotion moves.
    private func holdsPaneOverlay(_ session: Session) -> Bool {
        OverlayPane.allCases.contains { session.paneOverlay($0) != nil || session.remoteOverlays.slot($0) != nil }
    }

    /// `Session.dropUnrealizedPaneOverlays` plus the tree invalidation a dropped slot owes.
    public func dropUnrealizedPaneOverlays(of session: Session) {
        if session.dropUnrealizedPaneOverlays() { scheduleTreeChanged() }
        showWaitingReviews(of: session)
    }

    /// Opens a pane-scoped overlay covering `pane` only, leaving the sibling pane live and interactive.
    /// Behaves like `openOverlay` in every respect but geometry and scope: the surface is created lazily by
    /// the pane, `wait` holds it after the command exits, and `backgroundColor`/`cwd` are per-overlay, so
    /// two open at once carry their own. Always full-pane — no size percent. Returns nil on success, else
    /// the reason, so the control arm can pick its error string. NOT persisted.
    public func openPaneOverlay(_ sessionID: UUID, pane: OverlayPane, command: String, cwd: String? = nil,
                                wait: Bool = false,
                                backgroundColor: String? = nil) -> PaneOverlayOpenFailure? {
        guard let session = session(withID: sessionID) else { return .unknownSession }
        guard session.paneOverlay(pane) == nil else { return .alreadyOpen }
        // an unrendered pane never gets a nonzero backing size, so its surface would never be created and
        // the slot would sit active with no program — reject instead of opening a dead overlay.
        guard session.rendersPane(pane) else { return .paneNotVisible }
        session.setPaneOverlayExitCode(nil, pane: pane)
        session.remoteOverlays.clearFailure(pane)
        var overlay = PaneOverlay(command: command, cwd: cwd, backgroundColor: backgroundColor, wait: wait)
        overlay.holdsSessionCover = session.coverOverlayActive
        session.setPaneOverlay(overlay, pane: pane)
        scheduleTreeChanged()
        return nil
    }

    /// Records a pane overlay program's exit status so `session.overlay.result --pane` can report it after
    /// the overlay closes. No-op for an unknown id.
    public func recordPaneOverlayExit(_ sessionID: UUID, pane: OverlayPane, code: Int) {
        session(withID: sessionID)?.setPaneOverlayExitCode(code, pane: pane)
    }

    /// Closes a pane overlay: clears the slot AND tears down its surface — ephemeral like the session-wide
    /// overlay, never kept alive. The exit code SURVIVES, cleared only by the next open on that pane. Used
    /// on explicit close and when the program exits. No-op (false) with no overlay on that pane.
    @discardableResult public func closePaneOverlay(_ sessionID: UUID, pane: OverlayPane) -> Bool {
        guard let session = session(withID: sessionID), session.paneOverlay(pane) != nil else { return false }
        releasePaneOverlay(pane, of: session)
        return true
    }

    /// releasePaneOverlay is `releaseOverlay` for one pane's slot.
    func releasePaneOverlay(_ pane: OverlayPane, of session: Session) {
        guard let overlay = session.paneOverlay(pane) else { return }
        if let page = overlay.html { dropPageCandidate(page.id.uuidString, in: session) }
        HtmlOverlayReleases.shared.release(overlay.html)
        session.setPaneOverlay(nil, pane: pane)
        clearProgress(of: session.paneOverlaySurface(pane), reason: .closed)
        session.paneOverlaySurface(pane)?.teardown()
        session.setPaneOverlaySurface(nil, pane: pane)
        if let replica = overlay.replica { session.onReplicaOverlayClosed?(replica.job) }
        if let review = overlay.html?.source.reviewID { forgetReview(review, in: session) }
        placeWaitingReviews(of: session)
        scheduleTreeChanged()
    }

    /// Toggles the scratch terminal — a third, full-overlay login shell. Its surface is created lazily by the
    /// detail pane and, like the split, kept alive when hidden, so a re-show reuses the same shell. Not
    /// persisted, so no `save()`.
    /// `emitVisibility: false` is for a teardown-and-respawn whose final shown state equals its initial one,
    /// where a hidden-then-shown pair would break the "real change only" contract of `pane.scratch`.
    public func toggleScratch(_ sessionID: UUID, emitVisibility: Bool = true) {
        guard let session = session(withID: sessionID) else { return }
        session.scratchActive.toggle()
        if emitVisibility { emitPaneVisibility(.paneScratch, session: session, shown: session.scratchActive) }
        publishPaneLayout(session)
    }

    /// closeScratch hides the scratch and tears down its surface, ending the Live daemon its shell ran in, so the next
    /// show starts a fresh shell. False with no scratch surface.
    @discardableResult public func closeScratch(_ sessionID: UUID, emitVisibility: Bool = true) -> Bool {
        guard let session = session(withID: sessionID), let scratch = session.scratchSurface else { return false }
        let daemon = headless ? nil : session.localScratchIdentity
        let wasShown = session.scratchActive
        session.scratchActive = false
        if wasShown, emitVisibility { emitPaneVisibility(.paneScratch, session: session, shown: false) }
        // a search bar pinned to the scratch being torn down would stay stuck; guarded on identity so a
        // search owned by the main/split pane survives.
        if session.searchSurface === scratch { session.clearSearch() }
        releaseScratchOwnedState(of: session, token: scratch.paneToken)
        scratch.teardown()
        session.scratchSurface = nil
        session.scratchGeneration += 1
        // a requested-Live fallback runs a plain shell beside the daemon it keeps for the next Live launch
        if let daemon, scratch.paneToken == daemon.uuidString {
            endLiveScratch(daemon, of: session)
        } else if wasShown {
            publishPaneLayout(session)
        }
        return true
    }

    /// replaceScratch closes the scratch and ends this instance's saved Live scratch daemon whatever the surface runs,
    /// so `session.scratch --command` starts its program in a new daemon. False with neither to end.
    @discardableResult public func replaceScratch(_ sessionID: UUID, emitVisibility: Bool = true) -> Bool {
        let closed = closeScratch(sessionID, emitVisibility: emitVisibility)
        guard let session = session(withID: sessionID), !headless, let daemon = session.localScratchIdentity else { return closed }
        // a relaunch restores it hidden with no surface; a requested-Live fallback shows a plain shell beside it
        releaseScratchOwnedState(of: session, token: daemon.uuidString)
        endLiveScratch(daemon, of: session)
        return true
    }

    /// recordLiveScratch saves `identity` as the daemon behind the Live scratch of a local row, so a relaunch adopts it.
    public func recordLiveScratch(_ sessionID: UUID, identity: UUID) {
        guard let session = session(withID: sessionID), session.remoteHost == nil, session.content == .terminal,
              session.scratchDaemon?.identity != identity else { return }
        session.scratchDaemon = Session.ScratchDaemon(identity: identity, shown: false)
        savePaneLayout(session)
        scheduleTreeChanged()
    }

    /// forgetSavedScratch drops a saved scratch daemon a launch that did not request Live sessions cannot use.
    public func forgetSavedScratch(_ sessionID: UUID) {
        guard let session = session(withID: sessionID), session.localScratchIdentity != nil else { return }
        session.scratchDaemon = nil
        savePaneLayout(session)
        scheduleTreeChanged()
    }

    private func endLiveScratch(_ identity: UUID, of session: Session) {
        if heldElsewhere?().panes.contains(identity) != true {
            ZmxLeadBook.shared.forget(pane: identity)
            paneFinalizer?([identity])
        }
        session.scratchDaemon = nil
        savePaneLayout(session)
        scheduleTreeChanged()
    }
}
