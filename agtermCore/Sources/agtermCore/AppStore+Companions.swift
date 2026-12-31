import Foundation

/// CompanionOptions configures a new companion; a nil `cwd` opens it in the parent's focused cwd.
public struct CompanionOptions: Equatable, Sendable {
    public var cwd: String?
    public var command: String?
    public var name: String?
    public var wait: Bool
    public var select: Bool
    public var tint: SidebarTint?

    public init(cwd: String? = nil, command: String? = nil, name: String? = nil, wait: Bool = false, select: Bool = true,
                tint: SidebarTint? = nil) {
        self.tint = tint
        self.cwd = cwd
        self.command = command
        self.name = name
        self.wait = wait
        self.select = select
    }
}

/// SessionContent is what a session shows: a terminal, or an HTML page with no shell under it (a page session).
public enum SessionContent: Equatable, Sendable {
    case terminal
    case page
}

/// PrimaryPaneExit is what a primary pane's exit did to its session.
public enum PrimaryPaneExit: Equatable, Sendable {
    case closed
    case promoted
    case respawned
}

public enum CompanionRefusal: Error, Equatable, Sendable {
    case noSuchSession
    case remoteParent
    case pageNotOpened(HtmlOverlayOpenFailure)
}

/// ConvertRefusal is why Convert to Companion changed nothing; `message` is the text every caller shows.
public enum ConvertRefusal: Error, Equatable, Sendable {
    case noSuchSession
    case alreadyCompanion
    case remoteSession

    public var message: String {
        switch self {
        case .noSuchSession: "no such session"
        case .alreadyCompanion: "already a companion"
        case .remoteSession: "convert it on the Mac it runs on"
        }
    }
}

extension AppStore {
    /// companions returns a parent's companions in sidebar order, and nothing for a companion.
    public func companions(of parentID: UUID) -> [Session] {
        guard let location = location(ofSession: parentID),
              workspaces[location.workspaceIndex].sessions[location.sessionIndex].parentID == nil else { return [] }
        let sessions = workspaces[location.workspaceIndex].sessions
        return Array(sessions[(location.sessionIndex + 1)..<Self.groupEnd(from: location.sessionIndex, in: sessions)])
    }

    public func parent(of session: Session) -> Session? {
        session.parentID.flatMap(self.session(withID:))
    }

    /// groupRoot is the parent a session restored under `recordedParent` joins: the recorded parent, or its own
    /// parent once Convert to Companion has made it a companion. Nesting is one level, so one hop is enough.
    func groupRoot(of recordedParent: UUID) -> UUID {
        session(withID: recordedParent)?.parentID ?? recordedParent
    }

    #if !os(iOS)
    /// addCompanion creates a companion after the parent's last one; a companion target means its parent.
    @discardableResult
    public func addCompanion(to targetID: UUID, options: CompanionOptions = CompanionOptions(),
                             recordsHistory: Bool = true) -> Result<Session, CompanionRefusal> {
        companionSlot(for: targetID, cwd: options.cwd).flatMap { slot in
            addSession(toWorkspace: slot.workspace, cwd: slot.cwd, command: options.command, name: options.name,
                       wait: options.wait, at: slot.index, select: options.select, tint: options.tint,
                       parentID: slot.parent, recordsHistory: recordsHistory).map(Result.success) ?? .failure(.noSuchSession)
        }
    }
    #endif

    /// convertToCompanion nests a local top-level session and its companions under a fresh session opened in its
    /// slot and focused cwd, then opens the converted session, waking a snooze that holds its alerts. With `opens`
    /// false, for a convert a viewer asked for, the selection stays. Returns the fresh parent.
    @discardableResult
    public func convertToCompanion(_ id: UUID, recordsHistory: Bool = true, opens: Bool = true) -> Result<Session, ConvertRefusal> {
        guard let session = session(withID: id), let location = location(ofSession: id) else { return .failure(.noSuchSession) }
        guard session.parentID == nil else { return .failure(.alreadyCompanion) }
        guard session.remoteHost == nil else { return .failure(.remoteSession) }
        // read before the regroup: companions(of:) answers nothing once the session is itself a companion
        let group = [session] + companions(of: id)
        guard let parent = addSession(toWorkspace: workspaces[location.workspaceIndex].id, cwd: session.focusedCwd,
                                      at: location.sessionIndex, select: false) else { return .failure(.noSuchSession) }
        group.forEach { $0.parentID = parent.id }
        if opens {
            wakeForOpen(id)
            if selectedSessionID != id { selectSession(id, recordsHistory: recordsHistory) }
        } else {
            holdSnoozeHiddenSelection()
        }
        scheduleTreeChanged()
        save()
        return .success(parent)
    }

    /// nest moves `id` and its companions under `parentID`, as Convert to Companion regroups a row under its new parent.
    public func nest(_ id: UUID, under parentID: UUID) {
        let group = Set([id] + companions(of: id).map(\.id))
        for session in workspaces.flatMap(\.sessions) where group.contains(session.id) { session.parentID = parentID }
        holdSnoozeHiddenSelection()
        scheduleTreeChanged()
        save()
    }

    /// closeExactly closes the rows `ids` names and answers the ids it closed. A companion `ids` leaves out stays open at
    /// the top level, where its closed parent was.
    public func closeExactly(_ ids: Set<UUID>) -> [UUID] {
        var closed: [UUID] = []
        for session in workspaces.flatMap(\.sessions) where ids.contains(session.id) && self.session(withID: session.id) != nil {
            let group = [session.id] + companions(of: session.id).map(\.id)
            let survivors = companions(of: session.id).filter { !ids.contains($0.id) }
            for survivor in survivors { survivor.parentID = nil }
            closeSession(session.id)
            for survivor in survivors where survivor.remoteHost != nil { onRemoteRowPromoted?(survivor) }
            closed += group.filter { ids.contains($0) && self.session(withID: $0) == nil }
        }
        return closed
    }

    /// revertConversion regroups what `convertToCompanion` nested under `parentID` back under `targetID` and restores
    /// the selection, so the fresh parent, now holding nobody, can be closed alone.
    public func revertConversion(_ parentID: UUID, target targetID: UUID, selected: UUID?) {
        for session in workspaces.flatMap(\.sessions) where session.parentID == parentID {
            session.parentID = session.id == targetID ? nil : targetID
        }
        if selectedSessionID != selected { selectSession(selected, recordsHistory: false) }
        scheduleTreeChanged()
        save()
    }

    #if !os(iOS)
    /// addPageCompanion creates a page companion showing `overlay` full size, with no shell under it; a page the
    /// slot refuses removes the row again.
    @discardableResult
    public func addPageCompanion(to targetID: UUID, overlay: HtmlOverlay, name: String? = nil, select: Bool = true,
                                 backgroundColor: String? = nil) -> Result<Session, CompanionRefusal> {
        companionSlot(for: targetID, cwd: nil).flatMap { slot in
            addPage(overlay, in: slot, name: name, select: select, backgroundColor: backgroundColor)
        }
    }

    /// addPageSession creates a top-level page session showing `overlay`, placed right after the anchor's whole
    /// group in its workspace. A remote anchor only places it: the page is always this Mac's own.
    @discardableResult
    public func addPageSession(after anchorID: UUID, overlay: HtmlOverlay, select: Bool = true,
                               backgroundColor: String? = nil) -> Result<Session, CompanionRefusal> {
        guard let anchor = session(withID: anchorID),
              let location = location(ofSession: (parent(of: anchor) ?? anchor).id) else { return .failure(.noSuchSession) }
        let workspace = workspaces[location.workspaceIndex]
        let cwd = anchor.localWorkingDirectory(reported: anchor.focusedCwd,
                                               homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
        let slot = SessionSlot(workspace: workspace.id, index: Self.groupEnd(from: location.sessionIndex, in: workspace.sessions),
                               parent: nil, cwd: cwd)
        return addPage(overlay, in: slot, name: nil, select: select, backgroundColor: backgroundColor)
    }
    #endif

    private func addPage(_ overlay: HtmlOverlay, in slot: SessionSlot, name: String?, select: Bool,
                         backgroundColor: String?) -> Result<Session, CompanionRefusal> {
        // only control creates page rows
        guard let page = addSession(toWorkspace: slot.workspace, cwd: slot.cwd, name: name, at: slot.index, select: select,
                                    parentID: slot.parent, content: .page, recordsHistory: false) else {
            return .failure(.noSuchSession)
        }
        if let failure = openHtmlOverlay(page.id, pane: nil, overlay: overlay, sizePercent: nil,
                                         backgroundColor: backgroundColor) {
            closeSession(page.id)
            return .failure(.pageNotOpened(failure))
        }
        save()
        return .success(page)
    }

    #if !os(iOS)
    /// duplicateAsCompanion creates a companion copying a layout: `left` as its primary pane and, with `right`, a
    /// shown split on `axis` at `ratio`. A program plan becomes that pane's creation command, so the copy runs it
    /// like a `--command` session, with the source's session and pane ids in its arguments replaced by the copy's.
    @discardableResult
    public func duplicateAsCompanion(of sourceID: UUID, left: DuplicateReplay.Plan, right: DuplicateReplay.Plan?,
                                     axis: SplitAxis = .leftRight, ratio: Double? = nil,
                                     select: Bool = true, recordsHistory: Bool = true) -> Result<Session, CompanionRefusal> {
        companionSlot(for: sourceID, cwd: left.workingDirectory).flatMap { slot in
            guard let source = session(withID: sourceID),
                  let copy = addSession(toWorkspace: slot.workspace, cwd: slot.cwd, at: slot.index,
                                        select: select, parentID: slot.parent, recordsHistory: recordsHistory) else {
                return .failure(.noSuchSession)
            }
            // Either command can mention the other terminal. Allocate both IDs before opening the split.
            let second = right.map { TerminalBlock(initialCwd: $0.workingDirectory) }
            let ids = identityRebinding(from: source, to: copy, splitID: second?.id)
            copy.initialCommand = left.rebinding(ids).command
            if let second, let right {
                second.initialCommand = right.rebinding(ids).command
                copy.splitRatio = ratio.map(AppStore.clampSplitRatio)
                openSplit(copy, terminal: second, axis: axis, focusesNewSplit: false)
            } else {
                save()
            }
            return .success(copy)
        }
    }
    #endif

    /// identityRebinding maps each id of `source` an argument may carry, including a pane's zmx daemon name, to
    /// the matching id of `copy`.
    private func identityRebinding(from source: Session, to copy: Session, splitID: UUID?) -> [String: String] {
        var ids = [source.id.uuidString: copy.id.uuidString]
        var panes = [(source.paneIdentity, copy.paneIdentity)]
        if let from = source.splitPaneIdentity, let splitID { panes.append((from, splitID)) }
        for (from, to) in panes {
            ids[from.uuidString] = to.uuidString
            ids[ZmxSupport.daemonName(for: from)] = ZmxSupport.daemonName(for: to)
        }
        return ids
    }

    private struct SessionSlot {
        let workspace: UUID
        let index: Int
        let parent: UUID?
        let cwd: String
    }

    #if !os(iOS)
    private func companionSlot(for targetID: UUID, cwd: String?) -> Result<SessionSlot, CompanionRefusal> {
        guard let target = session(withID: targetID) else { return .failure(.noSuchSession) }
        let parent = parent(of: target) ?? target
        guard let location = location(ofSession: parent.id) else { return .failure(.noSuchSession) }
        guard parent.remoteHost == nil else { return .failure(.remoteParent) }
        let workspace = workspaces[location.workspaceIndex]
        let cwd = cwd ?? parent.localWorkingDirectory(
            reported: parent.focusedCwd, homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
        return .success(SessionSlot(workspace: workspace.id, index: Self.groupEnd(from: location.sessionIndex, in: workspace.sessions),
                                      parent: parent.id, cwd: cwd))
    }
    #endif

    /// setSessionExpanded folds or unfolds a parent's companions and saves; false for a session without any.
    @discardableResult
    public func setSessionExpanded(_ id: UUID, expanded: Bool) -> Bool {
        guard let session = session(withID: id), !companions(of: id).isEmpty else { return false }
        guard session.isExpanded != expanded else { return true }
        session.isExpanded = expanded
        scheduleTreeChanged()
        save()
        return true
    }

    /// companionsNeedingAttention lists a parent's companions that are blocked, completed or carry unseen
    /// notifications, the ones a folded parent row must still surface, less those a snooze holds.
    public func companionsNeedingAttention(of parentID: UUID) -> [Session] {
        companions(of: parentID).filter {
            !snoozeHoldsDelivery($0)
                && ($0.agentIndicator.status == .blocked || $0.agentIndicator.status == .completed || $0.unseenCount > 0)
        }
    }

    /// companionsByStatus lists a parent's companions that show an agent status, most urgent first by
    /// `attentionRank` and in sidebar order within one status, so the first decides a folded parent's marker. A companion
    /// a snooze holds is left out.
    public func companionsByStatus(of parentID: UUID) -> [Session] {
        companions(of: parentID).filter { $0.agentIndicator.status != .idle && !snoozeHoldsDelivery($0) }
            .sorted { $0.agentIndicator.status.attentionRank < $1.agentIndicator.status.attentionRank }
    }

    /// respawnMinimumUptime is how long a respawned shell must run before its exit respawns it again: one exiting
    /// sooner (a broken shell or profile, a failing Live attach) would otherwise respawn forever.
    static let respawnMinimumUptime: TimeInterval = 2

    // a remote row is respawned by its owner on the other Mac, never here
    func respawnsOnLastPaneExit(_ session: Session, now: Date) -> Bool {
        guard session.remoteHost == nil, !companions(of: session.id).isEmpty else { return false }
        return session.lastRespawnAt.map { now.timeIntervalSince($0) >= Self.respawnMinimumUptime } ?? true
    }

    // the launch payload is cleared so an exited `--command` parent never reruns it; the observed respawn
    // count is what makes the deck mount a host for the new shell
    func respawnPrimaryPane(_ session: Session, now: Date) {
        session.lastRespawnAt = now
        let panes = [session.paneIdentity] + [session.splitPaneIdentity].compactMap { $0 }
        if let hud = session.hudPaneIdentity, panes.contains(hud) { closeHud(session.id) }
        if let ask = session.askPaneIdentity, panes.contains(ask) { session.cancelPendingAsk() }
        for pane in panes { heldQuestions?.handBack(pane: pane) }
        cancelReviews(ofPanes: panes, in: session)
        let exited = [session.surface, session.splitSurface].compactMap { $0 }
        clearPaneProgress(of: session, reason: .exited)
        exited.forEach { $0.teardown() }
        session.surface = nil
        session.splitSurface = nil
        if session.searchSurface == nil || exited.contains(where: { $0 === session.searchSurface }) { session.clearSearch() }
        disposeMailboxes(panes)
        // the exited daemons are gone; a headless origin re-adds the respawned one once it runs
        session.daemonBackedPanes.removeAll()
        let wasShown = session.isSplit
        forgetSplit(of: session)
        session.splitFocused = false
        session.dropPaneChoice()
        ZmxLeadBook.shared.forget(pane: session.paneIdentity)
        session.initialCwd = session.currentCwd ?? session.initialCwd
        session.initialCommand = nil
        session.commandWait = false
        session.foregroundCommand = nil
        session.clearPendingRestoreOverrides()
        session.oscTitle = nil
        if let page = session.paneOverlay(.left)?.html { dropPageCandidate(page.id.uuidString, in: session) }
        clearProgress(of: session.leftOverlaySurface, reason: .closed)
        session.teardownPaneOverlay(.left)
        session.paneActivity[.left] = nil
        session.paneActivity[.right] = nil
        if session.reportedIndicator.status != .idle, session.reportedIndicator.statusPane != .scratch {
            showRemainingActivity(of: session)
        }
        session.primaryRespawns &+= 1
        if wasShown { emitPaneVisibility(.paneSplit, session: session, shown: false) }
        scheduleTreeChanged()
        savePaneLayout(session)
    }

    static func groupEnd(from index: Int, in sessions: [Session]) -> Int {
        var end = index + 1
        while end < sessions.count, sessions[end].parentID != nil { end += 1 }
        return end
    }

    // a slot in front of a companion moves past the rest of its group
    static func topLevelInsertionIndex(_ index: Int, in sessions: [Session]) -> Int {
        var slot = max(0, min(index, sessions.count))
        while slot < sessions.count, sessions[slot].parentID != nil { slot += 1 }
        return slot
    }

    func insertionIndex(for session: Session, near index: Int, in sessions: [Session]) -> Int {
        guard let parentID = session.parentID, let parent = sessions.firstIndex(where: { $0.id == parentID }) else {
            return Self.topLevelInsertionIndex(index, in: sessions)
        }
        return min(max(index, parent + 1), Self.groupEnd(from: parent, in: sessions))
    }

    // a link naming no top-level session in the list, which only a hand-edited snapshot produces, is dropped
    static func regroupedCompanions(_ sessions: [Session]) -> [Session] {
        let parents = Set(sessions.filter { $0.parentID == nil }.map(\.id))
        for session in sessions where session.parentID.map({ !parents.contains($0) }) == true {
            session.parentID = nil
        }
        let companions = sessions.compactMap { session in session.parentID.map { (parent: $0, session: session) } }
        let byParent = Dictionary(grouping: companions, by: \.parent).mapValues { $0.map(\.session) }
        return sessions.filter { $0.parentID == nil }.flatMap { [$0] + (byParent[$0.id] ?? []) }
    }
}
