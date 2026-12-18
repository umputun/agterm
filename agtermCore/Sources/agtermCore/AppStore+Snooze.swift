import Foundation

// only a session's own snooze is stored; a companion's return time and mode are derived from its own and its parent's.
extension AppStore {

    // MARK: - Predicates

    /// isSnoozed says `session` is held back by its own snooze or its parent's, visible right now or not.
    public func isSnoozed(_ session: Session) -> Bool {
        activeSnooze(session) != nil || parentSnooze(of: session) != nil
    }

    /// snoozeReturn is when `session` comes back: the later of its own and its parent's return time.
    public func snoozeReturn(of session: Session) -> Date? {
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
    public func isSnoozeHidden(_ session: Session) -> Bool {
        snoozeHiddenIDs().contains(session.id)
    }

    /// snoozeHiddenIDs is every session the sidebar leaves out, computed once for a filter pass. A parent shown as
    /// context for a companion visible on its own stays in, and never brings its other companions with it.
    public func snoozeHiddenIDs() -> Set<UUID> {
        let all = workspaces.flatMap(\.sessions)
        guard all.contains(where: { $0.snooze != nil }) else { return [] }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var hidden = Set<UUID>()
        var context = Set<UUID>()
        for session in all {
            let own = activeSnooze(session)
            let parent = session.parentID.flatMap { byID[$0] }
            let inherited = parent.flatMap(activeSnooze)
            guard own != nil || inherited != nil else { continue }
            if session.snoozeShowing || session.id == snoozeHeldSessionID {
                if let parent, inherited != nil { context.insert(parent.id) }
                continue
            }
            if own == nil, parent?.snoozeShowing == true { continue }
            hidden.insert(session.id)
        }
        return hidden.subtracting(context)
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

    private func activeSnooze(_ session: Session) -> SessionSnooze? {
        guard let snooze = session.snooze, snooze.until > snoozeClock else { return nil }
        return snooze
    }

    private func parentSnooze(of session: Session) -> SessionSnooze? {
        session.parentID.flatMap { self.session(withID: $0) }.flatMap(activeSnooze)
    }

    // MARK: - Local mutations

    /// snooze snoozes the local sessions `ids` until `until`, all with one return time. Without `mode` a new snooze
    /// takes `snoozeWakeDefault` and an existing one keeps its mode. Refuses a time that is not finite and ahead.
    @discardableResult
    public func snooze(_ ids: [UUID], until: Date, mode: SnoozeWakeMode? = nil) -> Bool {
        let now = snoozeNow()
        guard until.timeIntervalSince1970.isFinite, until > now else { return false }
        let targets = ids.compactMap { session(withID: $0) }.filter { $0.remoteHost == nil }
        guard !targets.isEmpty else { return false }
        snoozeClock = now
        for session in targets {
            session.snooze = SessionSnooze(until: until, mode: mode ?? activeSnooze(session)?.mode ?? snoozeWakeDefault)
            session.snoozeShowing = false
        }
        snoozeChanged()
        repairSnoozeHiddenSelection()
        return true
    }

    /// setSnoozeMode changes the mode of a session snoozed on its own; refused on one that is not, so an expired
    /// snooze is never recreated by a mode change.
    @discardableResult
    public func setSnoozeMode(_ id: UUID, mode: SnoozeWakeMode) -> Bool {
        guard let session = session(withID: id), session.remoteHost == nil, let snooze = activeSnooze(session) else { return false }
        guard snooze.mode != mode else { return true }
        session.snooze?.mode = mode
        snoozeChanged()
        return true
    }

    /// unsnooze clears the local sessions `ids`, and the parent of any of them that it still hides.
    @discardableResult
    public func unsnooze(_ ids: [UUID]) -> Bool {
        var cleared = false
        for session in ids.compactMap({ session(withID: $0) }) where session.remoteHost == nil {
            for target in [session, session.parentID.flatMap { self.session(withID: $0) }].compactMap(\.self)
            where target.snooze != nil {
                target.snooze = nil
                target.snoozeShowing = false
                cleared = true
            }
        }
        if cleared { snoozeChanged() }
        return cleared
    }

    // MARK: - Selection

    /// hasSnoozedParent says `session` is a companion whose parent is snoozed, showing or not. A follow or a creation
    /// never selects such a companion.
    public func hasSnoozedParent(_ session: Session) -> Bool {
        parentSnooze(of: session) != nil
    }

    /// openSession is an explicit open: it wakes `id` when its delivery is held, and the snoozed parent still hiding
    /// it, then selects it. Nil, with the selection unchanged, for an unknown id or a mirrored row only its origin wakes.
    @discardableResult
    public func openSession(_ id: UUID, sidebarSelection: [UUID]? = nil, recordsHistory: Bool = true) -> AgentIndicator? {
        guard wakeForOpen(id) else { return nil }
        return selectSession(id, sidebarSelection: sidebarSelection, recordsHistory: recordsHistory)
    }

    /// wakeForOpen is `openSession`'s wake, for an explicit open that sets the selection itself.
    @discardableResult
    public func wakeForOpen(_ id: UUID) -> Bool {
        guard let session = session(withID: id) else { return false }
        guard snoozeHoldsDelivery(session) else { return true }
        guard session.remoteHost == nil else { return false }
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

    // MARK: - Time

    /// sweepSnoozes advances the snooze clock to now, clears every local snooze whose time passed, and re-arms the
    /// timer for the next return. Runs on the timer, at restore, at display wake and on a clock change. A mirrored
    /// row is never cleared here: past its cached time it shows again, and the origin's clear arrives on its stream.
    public func sweepSnoozes() {
        let snoozed = workspaces.flatMap(\.sessions).filter { $0.snooze != nil }
        guard !snoozed.isEmpty else {
            snoozeTicker.cancel()
            return
        }
        let previous = snoozeClock
        let now = snoozeNow()
        snoozeClock = now
        // a mirrored row returns without a local write, possibly for as long as its origin stays offline, so its
        // crossing alone has to announce the change
        let crossed = snoozed.contains { $0.remoteHost != nil && ($0.snooze?.until).map { $0 > previous && $0 <= now } == true }
        var cleared = false
        for session in snoozed where session.remoteHost == nil && (session.snooze?.until ?? now) <= now {
            session.snooze = nil
            session.snoozeShowing = false
            cleared = true
        }
        if cleared || crossed { scheduleTreeChanged() }
        if cleared { save() }
        armSnoozeTick()
    }

    func snoozeChanged() {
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
