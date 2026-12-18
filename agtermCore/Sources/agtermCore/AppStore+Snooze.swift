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
        guard all.contains(where: Self.carriesSnooze) else { return [] }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var hidden = Set<UUID>()
        var context = Set<UUID>()
        for session in all {
            let own = activeSnooze(session)
            let parent = session.parentID.flatMap { byID[$0] }
            let inherited = inheritedSnooze(of: session, parent: parent)
            guard own != nil || inherited != nil, !session.snoozeShowing,
                  session.id != snoozeHeldSessionID || session.id != selectedSessionID else { continue }
            if own == nil, inheritedShowing(of: session, parent: parent) { continue }
            hidden.insert(session.id)
        }
        // a visible child keeps its parent here in view, whatever made it visible and whichever origin hid the parent
        for session in all where !hidden.contains(session.id) {
            if let parent = session.parentID, hidden.contains(parent) { context.insert(parent) }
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

    func activeSnooze(_ session: Session) -> SessionSnooze? {
        guard let snooze = session.snooze, snooze.until > snoozeClock else { return nil }
        return snooze
    }

    private func parentSnooze(of session: Session) -> SessionSnooze? {
        inheritedSnooze(of: session, parent: session.parentID.flatMap { self.session(withID: $0) })
    }

    // an attached session's origin says what it inherits, its grouping here being free to differ
    private func inheritedSnooze(of session: Session, parent: Session?) -> SessionSnooze? {
        guard let mirrored = session.mirroredParentSnooze else { return parent.flatMap(activeSnooze) }
        return mirrored.snooze.flatMap { $0.until > snoozeClock ? $0 : nil }
    }

    private func inheritedShowing(of session: Session, parent: Session?) -> Bool {
        session.mirroredParentSnooze?.showing ?? parent?.snoozeShowing ?? false
    }

    private static func carriesSnooze(_ session: Session) -> Bool {
        session.snooze != nil || session.mirroredParentSnooze?.snooze != nil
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
        guard let session = session(withID: id), session.remoteHost == nil, let snooze = activeSnooze(session) else { return false }
        guard snooze.mode != mode else { return true }
        let held = snoozeHeldIDs()
        session.snooze?.mode = mode
        snoozeChanged(since: held)
        return true
    }

    /// applySnooze is `session.snooze` on the local session `id`: a time snoozes it or replaces its time, a mode alone
    /// changes the mode of its own snooze. Answers the refusal, nil when applied.
    public func applySnooze(_ id: UUID, until: Date?, mode: SnoozeWakeMode?) -> String? {
        guard let session = session(withID: id) else { return "no such session: \(id.uuidString)" }
        guard session.remoteHost == nil else { return "\(session.displayName) is snoozed on the Mac or server it runs on" }
        if let until { return snooze([id], until: until, mode: mode) ? nil : "--until must be a time in the future" }
        guard let mode else { return "session.snooze requires --until or --wake" }
        return setSnoozeMode(id, mode: mode) ? nil : "\(session.displayName) has no snooze of its own; --wake alone changes one"
    }

    /// unsnooze clears the local sessions `ids`, and the parent of any of them that it still hides.
    @discardableResult
    public func unsnooze(_ ids: [UUID]) -> Bool {
        let held = snoozeHeldIDs()
        var cleared = false
        for session in ids.compactMap({ session(withID: $0) }) where session.remoteHost == nil {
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

    // MARK: - Episodes and delivery

    /// snoozeHeldIDs is every session `snoozeHoldsDelivery` holds, computed once for a counting pass.
    public func snoozeHeldIDs() -> Set<UUID> {
        let all = workspaces.flatMap(\.sessions)
        guard all.contains(where: Self.carriesSnooze) else { return [] }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(all.filter { session in
            !session.snoozeShowing && (activeSnooze(session) ?? inheritedSnooze(of: session, parent: session.parentID.flatMap { byID[$0] })) != nil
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
    /// the session, Wake When Blocked ends the snooze. The origin alone decides; a mirrored row reads `snoozeShowing`.
    public func noteSnoozeEpisode(_ session: Session) {
        guard session.remoteHost == nil else { return }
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
    /// mode change, a shorter own snooze falling back to its parent's, or a promotion. A mirrored row keeps its origin's.
    func settleSnoozeShowing(since held: Set<UUID>) {
        endSnoozeShowing(workspaces.flatMap(\.sessions).filter {
            $0.remoteHost == nil && $0.snoozeShowing && snoozeMode(of: $0) != .whileBlocked
        }, since: held)
    }

    // a session hidden again stays where it is selected until the user leaves it
    private func endSnoozeShowing(_ sessions: [Session], since held: Set<UUID>) {
        sessions.forEach { $0.snoozeShowing = false }
        if !sessions.isEmpty, let selected = selectedSessionID, snoozeHiddenIDs().contains(selected) { snoozeHeldSessionID = selected }
        applyNewSnoozeHolds(since: held)
    }

    /// releaseSnoozeHold ends the selected-until-left hold once the selection has left it.
    func releaseSnoozeHold() {
        guard let held = snoozeHeldSessionID, held != selectedSessionID else { return }
        snoozeHeldSessionID = nil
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

    // MARK: - Mirrored rows

    /// SnoozeBaseline is a viewer's snooze state before a mirror applies its origin's, read by `finishMirroredSnooze`.
    struct SnoozeBaseline {
        let held: Set<UUID>
        let hidden: Set<UUID>
        let showing: Set<UUID>
        let snoozes: [UUID: SessionSnooze]
        let inherited: [UUID: MirroredParentSnooze]
    }

    func snoozeBaseline() -> SnoozeBaseline {
        let sessions = workspaces.flatMap(\.sessions)
        return SnoozeBaseline(held: snoozeHeldIDs(), hidden: snoozeHiddenIDs(), showing: Set(sessions.filter(\.snoozeShowing).map(\.id)),
                              snoozes: ownSnoozes(sessions), inherited: mirroredParentSnoozes(sessions))
    }

    private func mirroredParentSnoozes(_ sessions: [Session]) -> [UUID: MirroredParentSnooze] {
        sessions.reduce(into: [:]) { result, session in result[session.id] = session.mirroredParentSnooze }
    }

    private func ownSnoozes(_ sessions: [Session]) -> [UUID: SessionSnooze] {
        sessions.reduce(into: [:]) { result, session in result[session.id] = session.snooze }
    }

    /// applyMirroredSnooze takes a row's snooze from its origin; nil, from an origin predating snooze, changes nothing.
    func applyMirroredSnooze(_ session: Session, _ wire: SnoozeWire?) {
        guard let wire else { return }
        let snooze = wire.snooze
        if session.snooze != snooze { session.snooze = snooze }
        if session.snoozeShowing != wire.showing { session.snoozeShowing = wire.showing }
        if let inherited = wire.inherited, session.mirroredParentSnooze != inherited { session.mirroredParentSnooze = inherited }
    }

    /// finishMirroredSnooze settles this viewer once a mirror applied its origin's snooze state. A selected session its
    /// origin stopped showing stays until the user leaves it, while a newly snoozed one moves the selection; sessions
    /// newly held are quieted and the next return is armed. The origin's episode tracking never runs here.
    func finishMirroredSnooze(since before: SnoozeBaseline) {
        // a new deadline on the snooze governing the session hides it again however it was shown before; a mode change does not
        func resnoozed(_ session: Session) -> Bool {
            let fresh = { (row: Session) in row.snooze.map { $0.until != before.snoozes[row.id]?.until } == true }
            if activeSnooze(session) != nil { return fresh(session) }
            if let mirrored = session.mirroredParentSnooze {
                return mirrored.snooze.map { $0.until != before.inherited[session.id]?.snooze?.until } == true
            }
            return session.parentID.flatMap(self.session(withID:)).map(fresh) == true
        }
        if let held = snoozeHeldSessionID.flatMap(session(withID:)), resnoozed(held) { snoozeHeldSessionID = nil }
        let hidden = snoozeHiddenIDs()
        if let selected = selectedSessionID.flatMap(session(withID:)), hidden.contains(selected.id), !before.hidden.contains(selected.id) {
            let parentShown = before.inherited[selected.id].map(\.showing) ?? selected.parentID.map(before.showing.contains) == true
            let shown = before.showing.contains(selected.id) || parentShown
            if shown, !resnoozed(selected) {
                snoozeHeldSessionID = selected.id
            } else {
                repairSnoozeHiddenSelection()
            }
        }
        applyNewSnoozeHolds(since: before.held)
        let sessions = workspaces.flatMap(\.sessions)
        if hidden != before.hidden || snoozeHeldIDs() != before.held || ownSnoozes(sessions) != before.snoozes
            || mirroredParentSnoozes(sessions) != before.inherited
            || Set(sessions.filter(\.snoozeShowing).map(\.id)) != before.showing {
            scheduleTreeChanged()
        }
        armSnoozeTick()
    }

    // MARK: - Time

    /// sweepSnoozes advances the snooze clock to now, clears every local snooze whose time passed, and re-arms the
    /// timer for the next return. Runs on the timer, at restore, at display wake and on a clock change. A mirrored
    /// row is never cleared here: past its cached time it shows again, and the origin's clear arrives on its stream.
    public func sweepSnoozes() {
        let snoozed = workspaces.flatMap(\.sessions).filter(Self.carriesSnooze)
        guard !snoozed.isEmpty else {
            snoozeTicker.cancel()
            return
        }
        let previous = snoozeClock
        let held = snoozeHeldIDs()
        let now = snoozeNow()
        snoozeClock = now
        // a mirrored row returns without a local write, possibly for as long as its origin stays offline, so its
        // crossing alone has to announce the change
        let crossed = snoozed.contains { session in
            session.remoteHost != nil && Self.snoozeTimes(session).contains { $0 > previous && $0 <= now }
        }
        var cleared = false
        for session in snoozed where session.remoteHost == nil && (session.snooze?.until ?? now) <= now {
            session.snooze = nil
            cleared = true
        }
        if cleared { settleSnoozeShowing(since: held) }
        if cleared || crossed { scheduleTreeChanged() }
        if cleared { save() }
        armSnoozeTick()
    }

    func snoozeChanged(since held: Set<UUID>) {
        settleSnoozeShowing(since: held)
        scheduleTreeChanged()
        save()
        armSnoozeTick()
    }

    private static func snoozeTimes(_ session: Session) -> [Date] {
        [session.snooze?.until, session.mirroredParentSnooze?.snooze?.until].compactMap(\.self)
    }

    func armSnoozeTick() {
        let next = workspaces.flatMap(\.sessions).flatMap(Self.snoozeTimes).filter { $0 > snoozeClock }.min()
        guard let next else {
            snoozeTicker.cancel()
            return
        }
        snoozeTicker.schedule(after: max(0, next.timeIntervalSince(snoozeNow()))) { [weak self] in
            self?.sweepSnoozes()
        }
    }
}
