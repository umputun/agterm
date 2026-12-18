import agtermCore
import Foundation

/// RestartFollow is one restart's wait for its new shell, read by the reply and settled by the watch that outlives it.
@MainActor
final class RestartFollow {
    let respawns: Int
    let deadline: ContinuousClock.Instant
    var leader: pid_t?
    var confirmedAt: ContinuousClock.Instant?
    var ended = false

    init(respawns: Int, deadline: ContinuousClock.Instant) {
        self.respawns = respawns
        self.deadline = deadline
    }
}

/// `session.restart`: ends a live pane's daemon and builds the pane a new surface whose daemon runs the
/// caller's line, the way a `session.new --command` pane is created, or the pane's foreground program again. `.claude/rules/control-api.md` owns
/// the contract.
extension ControlServer {
    private struct RestartTarget {
        let session: Session
        let view: GhosttySurfaceView
        let identity: UUID
        let daemon: String
        let client: ZmxClient
    }

    func restartSessionPane(_ target: String?, window: String?,
                            options: ControlSessionRestartOptions) async -> ControlResponse {
        let resolved: RestartTarget
        switch resolveRestartTarget(target, window: window, options: options) {
        case .failure(let response): return response
        case .success(let value): resolved = value
        }
        let (session, old, client) = (resolved.session, resolved.view, resolved.client)
        let lead = ZmxLeadAttachment(claim: false)
        guard let zmx = ZmxLaunch.configuration(paneIdentity: resolved.identity, pane: old.isSplitPane ? "split" : "primary",
                                                environment: old.env, lead: lead) else {
            return Self.restartFailure("live sessions are unavailable for this pane")
        }
        // a pane just created reads as backed before its daemon exists, and its launcher then attaches with a bare
        // `zmx attach`, which creates the daemon when none exists: killed before that attach, the daemon comes back
        // without the caller's line and the new pane joins it. A view can mount during the wait, so the leader and the
        // attach are read together, and nothing between that read and the kill suspends.
        let settled = await settledShell(of: old, identity: resolved.identity, daemon: resolved.daemon, client: client)
        // a session waiting out its undo window is not in an open store: killing its shell would leave undo
        // a dead pane to restore. One closed and reopened from Recent Closed is a new object with the same ids and
        // daemon name, so only identity tells it from the one this restart addressed.
        guard !old.isDestroyed, (resolved.view.isSplitPane ? session.splitSurface : session.surface) === old,
              library.store(forSession: session.id)?.session(withID: session.id) === session else {
            return Self.restartFailure("the pane changed before the restart; nothing was started")
        }
        guard let oldPid = settled.pid else { return Self.restartFailure("the pane's shell is not running") }
        guard settled.attached else {
            return Self.restartFailure("the pane's attachment to its shell could not be confirmed; nothing was changed")
        }
        var replay: RestartReplay.Launch?
        if options.command == nil {
            switch replayLaunch(of: old, leader: oldPid, client: client) {
            case .failure(let refusal): return Self.restartFailure(refusal.message)
            case .success(let launch): replay = launch
            }
        }
        // read before the kill: without it the restart could not tell when the old program is gone
        guard let program = client.foregroundJob(ofShell: oldPid) else {
            return Self.restartFailure("the process table cannot be read, so the old program could not be tracked; "
                + "nothing was changed")
        }
        holdOriginRestart(resolved.identity)
        var heldByFollow = false
        defer { if !heldByFollow { releaseOriginRestart(resolved.identity) } }
        switch client.killConfirmed(name: resolved.daemon) {
        case .killed: restartFollows[resolved.identity] = nil
        case .staleSocket: return Self.restartFailure("\(resolved.daemon) did not confirm the kill; nothing was started")
        case .failed(let reason): return Self.restartFailure("could not end the pane's shell: \(reason); nothing was started")
        }
        // an unspawned view would start its launcher if a layout or a spawn grant reached it during the waits below
        if !old.isRealized { old.retireSurface() }
        // claimed before the first suspension: the dead client's exit reaches the main queue during the
        // wait below and would close the pane
        old.claimProcessExit()
        // the dying client reports `unowned`, which would reattach to a daemon that is gone and close the pane
        ZmxLeadBook.shared.forget(pane: resolved.identity)
        // the new shell starts only once the old program is gone, so it cannot meet a held port or lock
        guard await programEnded(program, client: client) else {
            closeEndedPane(old, session: session, identity: resolved.identity)
            return Self.restartFailure("the old shell ended (pid \(oldPid)) but its program is still running; "
                + "nothing was started and the pane was closed")
        }
        guard let pane = session.paneRole(forIdentity: resolved.identity).map({ $0 == .right ? StatusPane.right : .left }),
              (pane == .right ? session.splitSurface : session.surface) === old,
              let store = library.store(forSession: session.id), store.session(withID: session.id) === session else {
            closeEndedPane(old, session: session, identity: resolved.identity)
            return Self.restartFailure("the old shell ended (pid \(oldPid)) and the pane changed during the restart; "
                + "nothing was started")
        }
        store.clearPaneOwnedState(session.id, pane: pane)
        // after the wait, which lets other requests run: mail sent to the old program meanwhile must not
        // reach the new one, and nothing between here and the replace suspends
        MessageBus.shared.dispose(pane: resolved.identity)
        let cwd = session.cwd(for: pane == .right ? .right : .left)
        let launch = PaneReattach(
            // the denylist was applied before the kill: a rejection here would start a plain shell instead
            command: ZmxSupport.attachCommand(zmx, replaying: replay?.argv, creationCommand: options.command, denylist: []),
            wait: false, environment: zmx.environment,
            workingDirectory: replay?.workingDirectory
                ?? (FileManager.default.fileExists(atPath: cwd) ? cwd : old.workingDirectory))
        guard let fresh = PaneLead.replace?(old, launch, lead) else {
            closeEndedPane(old, session: session, identity: resolved.identity)
            return Self.restartFailure("the old shell ended (pid \(oldPid)) and the pane could not be rebuilt; "
                + "it was closed")
        }
        guard fresh.isRealized else {
            // destroyed first: a surface that failed to create re-arms itself for the next layout or wake,
            // which would run the line after this error
            fresh.destroySurface()
            closeEndedPane(fresh, session: session, identity: resolved.identity)
            return Self.restartFailure("the old shell ended (pid \(oldPid)) and the new terminal could not be "
                + "created; the pane was closed")
        }

        heldByFollow = true
        guard let newPid = await follow(session, identity: resolved.identity, daemon: resolved.daemon, oldPid: oldPid) else {
            return Self.restartFailure("the old shell ended (pid \(oldPid)) and the replacement was requested but could not be "
                + "verified in time")
        }
        let receipt = ControlRestartReceipt(paneID: resolved.identity.uuidString, oldPid: oldPid, newPid: newPid,
                                            replayedArgv: replay?.argv)
        let replayed = replay.map { "; replay requested: \(CommandRestore.shellQuotedLine($0.argv))" } ?? ""
        return ControlResponse(ok: true, result: ControlResult(
            id: session.id.uuidString, text: "restarted \(pane.rawValue) pane: shell \(oldPid) -> \(newPid)\(replayed)",
            pane: pane.rawValue, restart: receipt))
    }

    /// follow waits for `daemon`'s new shell, taking over the pane's restart hold: up to the reply's wait here, and
    /// up to the follow window in `watch`, which outlives the reply. Nil unless the new pane was seen running in time,
    /// a held one only once its command has run.
    private func follow(_ session: Session, identity: UUID, daemon: String, oldPid: pid_t) async -> pid_t? {
        let launched = ContinuousClock.now
        let entry = RestartFollow(respawns: session.primaryRespawns, deadline: launched + restartWaits.follow)
        restartFollows[identity] = entry
        Task { await watch(entry, session: session, identity: identity, daemon: daemon, oldPid: oldPid) }
        let deadline = launched + restartWaits.shell
        while entry.confirmedAt == nil, !entry.ended, ContinuousClock.now < deadline {
            try? await Task.sleep(for: restartWaits.poll)
        }
        guard let confirmedAt = entry.confirmedAt, confirmedAt <= deadline else { return nil }
        return entry.leader
    }

    /// watch publishes the respawn once a new shell under `daemon` ran its command, then releases the hold. It gives up
    /// silently when the window ends, the pane closes past undo or respawns, or a later restart's kill takes the pane;
    /// an attach-only lead change keeps the pane and its daemon, so it keeps the watch.
    private func watch(_ entry: RestartFollow, session: Session, identity: UUID, daemon: String, oldPid: pid_t) async {
        defer {
            entry.ended = true
            releaseOriginRestart(identity)
            if restartFollows[identity] === entry { restartFollows[identity] = nil }
        }
        guard let lookup = restartLeader else { return }
        while ContinuousClock.now < entry.deadline {
            let pid = await Task.detached { lookup(daemon) }.value.flatMap { $0 == oldPid ? nil : $0 }
            let ran = if let pid { await hasRun(pid, daemon: daemon, lookup: lookup) } else { false }
            // checked after every read, so a close or a later restart during one cannot be published over
            guard ContinuousClock.now < entry.deadline, restartFollows[identity] === entry,
                  heldSession(session.id) === session,
                  session.paneRole(forIdentity: identity) != nil, session.primaryRespawns == entry.respawns else { return }
            if let pid, ran {
                entry.leader = pid
                entry.confirmedAt = .now
                originPaneConfirmed(identity)
                publishRespawn(session: session.id, daemon: daemon)
                return
            }
            try? await Task.sleep(for: restartWaits.poll)
        }
    }

    /// hasRun reports whether the daemon's shell `pid` left zmx's hold. An unreadable argv counts only while the
    /// daemon still names that pid: a setuid program withholds its argv, and so does a pid that no longer exists.
    private func hasRun(_ pid: pid_t, daemon: String, lookup: @escaping @Sendable (String) -> pid_t?) async -> Bool {
        if let argv = restartArgv(pid) { return !CommandRestore.isHeldCreation(argv) }
        return await Task.detached { lookup(daemon) }.value == pid
    }

    private func replayLaunch(of view: GhosttySurfaceView, leader: pid_t,
                              client: ZmxClient) -> Result<RestartReplay.Launch, RestartReplay.Refusal> {
        // a failed leader scan drops the cached leaders, so a daemon that is gone cannot answer for the pane
        zmxForegroundResolver?.acceptLeaderSnapshot(client.sessionLeaderPIDs())
        let shell = ProcessInfo.processInfo.environment["SHELL"].map(CommandRestore.basename)
        let observation = ForegroundProcess.replayObservation(for: view, shellBasename: shell,
                                                              zmxResolver: zmxForegroundResolver, leader: leader)
        return RestartReplay.resolve(observation, shell: shell, denylist: GhosttyApp.shared.restoreDenylist)
    }

    private func resolveRestartTarget(_ target: String?, window: String?, options: ControlSessionRestartOptions)
        -> ControlTargetResolver.Resolution<RestartTarget> {
        let store: AppStore, sessionID: UUID
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return .failure(response)
        case .success(let resolved): (store, sessionID) = resolved
        }
        guard let session = store.session(withID: sessionID) else {
            return .failure(Self.restartFailure("no such session: \(target ?? "active")"))
        }
        if let host = session.remoteHost {
            return .failure(Self.restartFailure("session.restart needs a local pane; this session runs on \(host)"))
        }
        // a token that resolves to nothing is refused even beside `--pane`: the role may by now name a
        // different terminal than the one the caller meant to end
        if let token = options.paneID, session.paneRole(forToken: token) == nil {
            return .failure(Self.restartFailure("unknown pane id: \(token)"))
        }
        let pane: StatusPane
        switch session.paneAddress(token: options.paneID, pane: options.pane) {
        case .unknownToken(let token): return .failure(Self.restartFailure("unknown pane id: \(token)"))
        case .pane(.scratch), .pane(nil):
            return .failure(Self.restartFailure("session.restart does not address the scratch pane"))
        case .pane(let resolved?): pane = resolved
        }
        if pane == .right, session.splitSurface == nil {
            return .failure(Self.restartFailure(Self.missingSplit(session)))
        }
        guard let view = (pane == .right ? session.splitSurface : session.surface) as? GhosttySurfaceView,
              let identity = UUID(uuidString: view.paneToken) else {
            return .failure(Self.restartFailure("session not realized"))
        }
        guard let daemon = view.zmxSessionName, let client = zmxClient else {
            return .failure(Self.restartFailure("session.restart needs Live sessions mode; this pane has no live shell to replace"))
        }
        return .success(RestartTarget(session: session, view: view, identity: identity, daemon: daemon, client: client))
    }

    /// closeEndedPane runs the exit transition the restart claimed, for a restart that stops after its
    /// kill: the pane has no shell, and with its exit claimed nothing else would ever close it.
    ///
    /// A session soft-closed meanwhile sits in a pending close, where undo would restore that dead pane, so
    /// the close is made final instead.
    private func closeEndedPane(_ view: GhosttySurfaceView, session: Session, identity: UUID) {
        if let store = library.store(forSession: session.id) {
            agtermApp.handlePaneExit(view, store: store, sessionID: session.id, library: library,
                                     alreadyFinalized: identity)
        } else {
            library.store(holdingSession: session.id)?.finalizePendingClose(ofSession: session.id)
        }
    }

    /// programEnded gives the old foreground program a second to act on the hangup the kill sent it, then
    /// kills it: a restart replaces the program, so one that ignores a hangup cannot stay. False when it
    /// outlives the kill too, as a program this user cannot signal does.
    private func programEnded(_ job: [ProcessRecord], client: ZmxClient) async -> Bool {
        for (grace, kills) in [(Duration.seconds(1), true), (.milliseconds(500), false)] {
            let deadline = ContinuousClock.now + grace
            while ContinuousClock.now < deadline {
                guard client.isRunning(job) else { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            if kills { client.forceEnd(job) }
        }
        return !client.isRunning(job)
    }

    /// settledShell returns `daemon`'s leader and whether `view` is attached, both from its last pass. A view not
    /// spawned yet has no client; a spawned one is attached once its zmx client reported a lead role. A destroyed view
    /// ends the wait, since nothing it reports can change.
    private func settledShell(of view: GhosttySurfaceView, identity: UUID, daemon: String,
                              client: ZmxClient) async -> (pid: pid_t?, attached: Bool) {
        let deadline = ContinuousClock.now + restartWaits.attach
        while true {
            let pid = client.sessionLeaderPIDs()?[daemon]
            let attached = !view.isRealized || ZmxLeadBook.shared.role(pane: identity) != nil
            if pid != nil && attached || view.isDestroyed || ContinuousClock.now >= deadline { return (pid, attached) }
            try? await Task.sleep(for: restartWaits.poll)
        }
    }

    /// shell returns the leader pid the client's scan reports for `daemon` once it differs from `otherThan`, nil
    /// when none shows up in time.
    func shell(daemon: String, otherThan: pid_t?, client: ZmxClient, within wait: Duration) async -> pid_t? {
        let deadline = ContinuousClock.now + wait
        while ContinuousClock.now < deadline {
            if let pid = client.sessionLeaderPIDs()?[daemon], pid != otherThan { return pid }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private static func restartFailure(_ message: String) -> ControlResponse {
        ControlResponse(ok: false, error: message)
    }
}
