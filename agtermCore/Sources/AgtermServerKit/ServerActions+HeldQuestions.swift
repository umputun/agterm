import Foundation
import agtermCore

/// agterm-server holds an agent question for the phone list while a phone is paired, no attached Mac is in use and no
/// terminal is attached to the pane; either arriving while it is held hands it back to the terminal.
extension ServerActions {
    static let heldSweepInterval: Duration = .seconds(2)
    static let listingLife: TimeInterval = 5

    public var heldQuestions: HeldQuestions? { store.heldQuestions }

    func wireHeldQuestions(_ push: PhonePush?) {
        let book = HeldQuestions()
        store.heldQuestions = book
        store.mayHoldQuestion = { [weak self] _, pane in self?.mayHoldQuestion(pane: pane) ?? false }
        book.onReleased = { [weak self] hold in
            guard let self, let session = store.session(withID: hold.session) else { return }
            store.noteSnoozeEpisode(session)
        }
        book.onChange = { [weak self, weak book] in
            guard let self, let book else { return }
            streams.activityPublisher.markDirty()
            streams.presentationHub.publishHeld(book.heldPanes)
            startHeldSweep()
        }
        streams.presentationHub.onHandBack = { [weak book] _, pane in book?.handBack(pane: pane) }
        if let push {
            push.held = book
            let window = catalog.id
            push.windowOf = { _ in window }
            push.paneQuiet = { [weak self] session, pane in self?.paneQuiet(session: session, pane: pane) ?? false }
            push.away = { [weak self] in self?.streams.presentationHub.viewerInUse() != true }
            store.phonePush = push
        }
    }

    /// startHeldSweep runs the sweep while a question is held; the loop ends with the last hold, so an idle host polls
    /// nothing.
    func startHeldSweep() {
        guard heldSweep == nil, store.heldQuestions?.held.isEmpty == false else { return }
        heldSweep = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.heldSweepInterval)
                guard let self else { return }
                await sweepHeldQuestions()
                // no suspension between this check and the clear, so a hold that arrives during the sweep keeps it going
                if store.heldQuestions?.held.isEmpty != false {
                    heldSweep = nil
                    return
                }
            }
        }
    }

    /// sweepHeldQuestions lists the daemons once, off the main actor, since that waits on zmx while hook polls and phone
    /// answers need the main actor.
    func sweepHeldQuestions() async {
        guard let book = store.heldQuestions else { return }
        book.sweep()
        guard !book.held.isEmpty else { return }
        let runner = panes.runner
        let listed = await Task.detached { try? runner.list() }.value
        for hold in book.held where store.session(withID: hold.session) == nil || !mayHold(pane: hold.pane, listed: listed) {
            book.cancel(hold.ask.id)
        }
    }

    /// paneQuiet is the push check: a paired phone and no attached Mac reporting `pane` in view. An attached client
    /// alone does not count, since a Mac keeps every attached session's daemon open.
    func paneQuiet(session: UUID, pane: UUID) -> Bool {
        phonePaired() && !streams.presentationHub.viewed(session: session, pane: pane)
    }

    /// mayHoldQuestion is a paired phone, no attached Mac in use and no client on the pane's daemon, judged on the
    /// observer's listing so `ask.agent` never waits on zmx. A listing older than `listingLife` counts as attached, so a
    /// stalled `zmx list` holds nothing.
    func mayHoldQuestion(pane: UUID) -> Bool {
        guard let listing = panes.listing, Date().timeIntervalSince(listing.at) < Self.listingLife else { return false }
        return mayHold(pane: pane, listed: listing.records)
    }

    /// mayHold judges `pane` on `listed`; an unreadable listing counts as attached.
    private func mayHold(pane: UUID, listed: [ZmxSessionRecord]?) -> Bool {
        guard phonePaired(), streams.presentationHub.viewerInUse() != true, let listed else { return false }
        return listed.first { $0.name == panes.daemonName(for: pane) }?.clients == 0
    }
}
