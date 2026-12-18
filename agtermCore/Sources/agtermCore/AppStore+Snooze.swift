import Foundation

// only a session's own snooze is stored; a companion's return time and mode are derived from its own and its parent's.
extension AppStore {

    // MARK: - Predicates

    /// isSnoozed says `session` is held back by its own snooze or its parent's, visible right now or not.
    public func isSnoozed(_ session: Session) -> Bool {
        activeSnooze(session) != nil || parentSnooze(of: session) != nil
    }

    /// snoozeReturn is when `session` comes back: the later of its own and its parent's return time.
    func snoozeReturn(of session: Session) -> Date? {
        [activeSnooze(session)?.until, parentSnooze(of: session)?.until].compactMap(\.self).max()
    }

    /// snoozeMode is the mode governing `session`: its own when it has a snooze of its own, else its parent's.
    public func snoozeMode(of session: Session) -> SnoozeWakeMode? {
        activeSnooze(session)?.mode ?? parentSnooze(of: session)?.mode
    }

    /// snoozeHoldsDelivery says alerts, badges and attention for `session` are held: it is snoozed and its own
    /// episode is not showing. Visible only as context or through the local hold still counts as held.
    public func snoozeHoldsDelivery(_ session: Session) -> Bool {
        isSnoozed(session) && !session.snoozeShowing
    }

    /// isSnoozeHidden says the sidebar leaves `session` out.
    func isSnoozeHidden(_ session: Session) -> Bool {
        snoozeHiddenIDs().contains(session.id)
    }

    /// snoozeHiddenIDs is every session the sidebar leaves out (`SnoozeVisibility.hidden`), computed once for a
    /// filter pass.
    public func snoozeHiddenIDs() -> Set<UUID> {
        let all = workspaces.flatMap(\.sessions)
        guard all.contains(where: { $0.snooze != nil }) else { return [] }
        let entries = all.map { session in
            SnoozeVisibility.Entry(id: session.id, parent: session.parentID, snooze: session.snooze, showing: session.snoozeShowing,
                                   pinned: session.id == snoozeHeldSessionID && session.id == selectedSessionID)
        }
        return SnoozeVisibility(entries, now: snoozeClock).hidden
    }

    /// allSessionsSnoozeHidden says the window holds sessions and the sidebar hides every one of them.
    public var allSessionsSnoozeHidden: Bool {
        let count = workspaces.reduce(0) { $0 + $1.sessions.count }
        return count > 0 && snoozeHiddenIDs().count == count
    }

    /// snoozedSessions lists every snoozed session, soonest return first.
    public func snoozedSessions() -> [Session] {
        workspaces.flatMap(\.sessions).compactMap { session in snoozeReturn(of: session).map { (session, $0) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// snoozeOwner is the session whose snooze Snooze for and Wake Mode change: its own, else the snoozed parent
    /// hiding it; nil when neither is snoozed. Unsnooze also ends a snoozed parent's snooze (`unsnooze`).
    public func snoozeOwner(of session: Session) -> Session? {
        if activeSnooze(session) != nil { return session }
        guard let parent = session.parentID.flatMap({ self.session(withID: $0) }), activeSnooze(parent) != nil else { return nil }
        return parent
    }

    func activeSnooze(_ session: Session) -> SessionSnooze? {
        guard let snooze = session.snooze, snooze.until > snoozeClock else { return nil }
        return snooze
    }

    private func parentSnooze(of session: Session) -> SessionSnooze? {
        session.parentID.flatMap { self.session(withID: $0) }.flatMap(activeSnooze)
    }

    // MARK: - Local mutations

    /// snooze snoozes the sessions `ids` until `until`, all with one return time. Without `mode` a new snooze
    /// takes `snoozeWakeDefault` and an existing one keeps its mode. Refuses a time that is not finite and ahead.
    @discardableResult
    public func snooze(_ ids: [UUID], until: Date, mode: SnoozeWakeMode? = nil) -> Bool {
        let now = snoozeNow()
        guard until.timeIntervalSince1970.isFinite, until > now else { return false }
        let targets = ids.compactMap { session(withID: $0) }
        guard !targets.isEmpty else { return false }
        let held = snoozeHeldIDs()
        snoozeClock = now
        for session in targets {
            session.snooze = SessionSnooze(until: until, mode: mode ?? activeSnooze(session)?.mode ?? snoozeWakeDefault)
            // a fresh snooze starts quiet for the sessions it governs, whatever episode they are in
            for governed in [session] + companions(of: session.id).filter({ activeSnooze($0) == nil }) {
                governed.snoozeShowing = false
                if snoozeHeldSessionID == governed.id { snoozeHeldSessionID = nil }
            }
        }
        snoozeChanged(since: held)
        repairSnoozeHiddenSelection()
        return true
    }

    /// setSnoozeMode changes the mode of a session snoozed on its own; refused on one that is not, so an expired
    /// snooze is never recreated by a mode change.
    @discardableResult
    public func setSnoozeMode(_ id: UUID, mode: SnoozeWakeMode) -> Bool {
        guard let session = session(withID: id), let snooze = activeSnooze(session) else { return false }
        guard snooze.mode != mode else { return true }
        let held = snoozeHeldIDs()
        session.snooze?.mode = mode
        snoozeChanged(since: held)
        return true
    }

    /// applySnooze is `session.snooze` on the session `id`: a time snoozes it or replaces its time, a mode alone
    /// changes the mode of its own snooze. Answers the refusal, nil when applied.
    public func applySnooze(_ id: UUID, until: Date?, mode: SnoozeWakeMode?) -> String? {
        guard let session = session(withID: id) else { return "no such session: \(id.uuidString)" }
        if let until { return snooze([id], until: until, mode: mode) ? nil : "--until must be a time in the future" }
        guard let mode else { return "session.snooze requires --until or --wake" }
        return setSnoozeMode(id, mode: mode) ? nil : "\(session.displayName) has no snooze of its own; --wake alone changes one"
    }

    /// unsnooze clears the sessions `ids`, and the parent of any of them that it still hides.
    @discardableResult
    public func unsnooze(_ ids: [UUID]) -> Bool {
        let held = snoozeHeldIDs()
        var cleared = false
        for session in ids.compactMap({ session(withID: $0) }) {
            for target in [session, session.parentID.flatMap { self.session(withID: $0) }].compactMap(\.self)
            where target.snooze != nil {
                target.snooze = nil
                target.snoozeShowing = false
                cleared = true
            }
        }
        if cleared { snoozeChanged(since: held) }
        return cleared
    }

    // MARK: - Selection

    /// hasSnoozedParent says `session` is a companion whose parent is snoozed, showing or not. A follow or a creation
    /// never selects such a companion.
    public func hasSnoozedParent(_ session: Session) -> Bool {
        parentSnooze(of: session) != nil
    }

    /// openSession is an explicit open: it wakes `id` when its delivery is held, and the snoozed parent still hiding
    /// it, then selects it. Nil, with the selection unchanged, for an unknown id. `reveals: false` asks the sidebar to
    /// leave the folded workspace and parent holding it folded and not to scroll to it.
    @discardableResult
    public func openSession(_ id: UUID, sidebarSelection: [UUID]? = nil, recordsHistory: Bool = true,
                            reveals: Bool = true) -> AgentIndicator? {
        guard wakeForOpen(id) else { return nil }
        let indicator = selectSession(id, sidebarSelection: sidebarSelection, recordsHistory: recordsHistory)
        if !reveals, let session = session(withID: id) { unrevealedSelection = (id, session.parentMoves) }
        return indicator
    }

    /// suppressesReveal is whether the sidebar must not reveal `id`: a `reveals: false` open selected it and no parent
    /// change has happened to it since.
    public func suppressesReveal(of id: UUID) -> Bool {
        guard let unrevealed = unrevealedSelection, unrevealed.session == id, let session = session(withID: id) else { return false }
        return session.parentMoves == unrevealed.parentMoves
    }

    /// wakeForOpen is `openSession`'s wake, for an explicit open that sets the selection itself.
    @discardableResult
    public func wakeForOpen(_ id: UUID) -> Bool {
        guard let session = session(withID: id) else { return false }
        guard snoozeHoldsDelivery(session) else { return true }
        unsnooze([id])
        return true
    }

    /// followSession is a `--follow` or the select a creation asked for: it selects `id` unless the sidebar hides it or
    /// its parent is snoozed, and answers whether it did.
    @discardableResult
    public func followSession(_ id: UUID, recordsHistory: Bool = false) -> Bool {
        guard let session = session(withID: id), !isSnoozeHidden(session), !hasSnoozedParent(session) else { return false }
        selectSession(id, recordsHistory: recordsHistory)
        return true
    }

    /// repairSnoozeHiddenSelection moves the selection off a session a snooze or a move just hid. A return never calls
    /// it: a session coming back may change the visible set under a sticky selection, which stays.
    func repairSnoozeHiddenSelection() {
        guard let selected = selectedSessionID, snoozeHiddenIDs().contains(selected) else { return }
        reselectIfSelectionHidden()
    }

    // MARK: - Episodes and delivery

    /// snoozeHeldIDs is every session `snoozeHoldsDelivery` holds, computed once for a counting pass.
    func snoozeHeldIDs() -> Set<UUID> {
        let all = workspaces.flatMap(\.sessions)
        guard all.contains(where: { $0.snooze != nil }) else { return [] }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(all.filter { session in
            !session.snoozeShowing && (activeSnooze(session) ?? session.parentID.flatMap { byID[$0] }.flatMap(activeSnooze)) != nil
        }.map(\.id))
    }

    /// countedUnseen sums the unseen notifications of `sessions` a snooze does not hold, the badge a workspace row and
    /// the Dock show.
    public func countedUnseen(_ sessions: [Session]) -> Int {
        let held = snoozeHeldIDs()
        return sessions.reduce(0) { held.contains($1.id) ? $0 : $0 + $1.unseenCount }
    }

    /// countedUnseen is `session`'s unseen badge, zero while a snooze holds its delivery.
    public func countedUnseen(of session: Session) -> Int {
        snoozeHoldsDelivery(session) ? 0 : session.unseenCount
    }

    /// noteSnoozeEpisode follows whether `session` waits on the user, blocked or holding a question, and acts on a
    /// change only, before that change is delivered. A waking mode acts at an episode's start: Show While Blocked shows
    /// the session, Wake When Blocked ends the snooze.
    public func noteSnoozeEpisode(_ session: Session) {
        guard !snoozeEpisodeKept else { return }
        let waiting = session.agentIndicator.status == .blocked || heldQuestions?.held.contains { $0.session == session.id } == true
        guard waiting != session.snoozeEpisode else { return }
        session.snoozeEpisode = waiting
        guard waiting else { return endSnoozeEpisode(session) }
        guard let mode = snoozeMode(of: session) else { return }
        switch mode {
        case .quiet: return
        case .whileBlocked:
            session.snoozeShowing = true
            scheduleTreeChanged()
        case .onBlocked:
            unsnooze([session.id])
        }
    }

    private func endSnoozeEpisode(_ session: Session) {
        guard session.snoozeShowing else { return }
        let held = snoozeHeldIDs()
        endSnoozeShowing([session], since: held)
        scheduleTreeChanged()
    }

    /// settleSnoozeShowing ends every `snoozeShowing` its governing mode no longer grants: after a return, an unsnooze, a
    /// mode change, a shorter own snooze falling back to its parent's, or a promotion.
    func settleSnoozeShowing(since held: Set<UUID>) {
        endSnoozeShowing(workspaces.flatMap(\.sessions).filter { $0.snoozeShowing && snoozeMode(of: $0) != .whileBlocked },
                         since: held)
    }

    private func endSnoozeShowing(_ sessions: [Session], since held: Set<UUID>) {
        sessions.forEach { $0.snoozeShowing = false }
        if !sessions.isEmpty { holdSnoozeHiddenSelection() }
        applyNewSnoozeHolds(since: held)
    }

    /// holdSnoozeHiddenSelection keeps the selected session where it is until the user leaves it when something other than
    /// a snooze or a move onto it hid it: its episode ending, or the companion that showed it as context leaving.
    func holdSnoozeHiddenSelection() {
        guard let selected = selectedSessionID, snoozeHeldSessionID != selected, snoozeHiddenIDs().contains(selected) else { return }
        snoozeHeldSessionID = selected
        scheduleTreeChanged()
    }

    /// releaseSnoozeHold ends the selected-until-left hold once the selection has left it. A new selection shown only as
    /// context of the released session is held in turn.
    func releaseSnoozeHold() {
        guard let held = snoozeHeldSessionID, held != selectedSessionID else { return }
        snoozeHeldSessionID = nil
        holdSnoozeHiddenSelection()
        scheduleTreeChanged()
    }

    /// applyNewSnoozeHolds quiets every session held now and not in `before`, inherited ones included: a deferred phone
    /// alert is dropped, delivered banners are cleared and a live block counts as already followed.
    func applyNewSnoozeHolds(since before: Set<UUID>) {
        for id in snoozeHeldIDs().subtracting(before) {
            phonePush?.suppress(id)
            onSnoozeHeld?(id)
            if let session = session(withID: id), session.agentIndicator.status == .blocked { session.autoFollowConsumed = true }
        }
    }

    // MARK: - Time

    /// sweepSnoozes advances the snooze clock to now, clears every snooze whose time passed, and re-arms the timer
    /// for the next return. Runs on the timer, at restore, at display wake and on a clock change.
    public func sweepSnoozes() {
        let snoozed = workspaces.flatMap(\.sessions).filter { $0.snooze != nil }
        guard !snoozed.isEmpty else {
            snoozeTicker.cancel()
            return
        }
        let held = snoozeHeldIDs()
        let now = snoozeNow()
        snoozeClock = now
        var cleared = false
        for session in snoozed where (session.snooze?.until ?? now) <= now {
            session.snooze = nil
            cleared = true
        }
        if cleared {
            settleSnoozeShowing(since: held)
            scheduleTreeChanged()
            save()
        }
        armSnoozeTick()
    }

    func snoozeChanged(since held: Set<UUID>) {
        settleSnoozeShowing(since: held)
        scheduleTreeChanged()
        save()
        armSnoozeTick()
    }

    private func armSnoozeTick() {
        let next = workspaces.flatMap(\.sessions).compactMap(\.snooze?.until).filter { $0 > snoozeClock }.min()
        guard let next else {
            snoozeTicker.cancel()
            return
        }
        snoozeTicker.schedule(after: max(0, next.timeIntervalSince(snoozeNow()))) { [weak self] in
            self?.sweepSnoozes()
        }
    }
}

// MARK: - Catalog rows

extension AppStore {
    /// SnoozeBaseline is what `settleCatalogSnooze` compares a catalog update against.
    struct SnoozeBaseline {
        let held: Set<UUID>
        let hidden: Set<UUID>
        let selected: UUID?
        let selectedParent: UUID?
    }

    func snoozeBaseline() -> SnoozeBaseline {
        SnoozeBaseline(held: snoozeHeldIDs(), hidden: snoozeHiddenIDs(), selected: selectedSessionID, selectedParent: activeSession?.parentID)
    }

    /// settleCatalogSnooze applies this Mac's snoozes to what a catalog update changed: a row restored with a snooze
    /// is swept and timed, and a row the server moved under another parent takes that parent's state. A selected row
    /// the update hid gives up the selection when it moved itself or its snooze was restored, and stays until left
    /// otherwise, as a local move leaves it. An update that changed no parent and restored no snooze changes nothing.
    func settleCatalogSnooze(since before: SnoozeBaseline, restored: Bool) {
        if restored { sweepSnoozes() }
        settleSnoozeShowing(since: before.held)
        guard let selected = selectedSessionID else { return }
        if selected != before.selected || activeSession?.parentID != before.selectedParent {
            if snoozeHeldSessionID == selected { snoozeHeldSessionID = nil }
            repairSnoozeHiddenSelection()
            return
        }
        guard !before.hidden.contains(selected), snoozeHiddenIDs().contains(selected) else { return }
        if restored { repairSnoozeHiddenSelection() } else { holdSnoozeHiddenSelection() }
    }
}
