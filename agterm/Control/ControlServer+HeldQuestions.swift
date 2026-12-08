import AppKit
import CoreGraphics
import agtermCore

extension ControlServer {
    /// macIdleLimit is how long without keyboard or mouse input the Mac stops counting as watched.
    static let macIdleLimit: TimeInterval = 120
    static let heldSweepInterval: UInt64 = 2_000_000_000

    var heldQuestions: HeldQuestions? { heldBook }

    func attachHeldQuestions(to store: AppStore) {
        store.heldQuestions = heldBook
        store.mayHoldQuestion = { [weak self] session, pane in self?.mayHoldQuestion(session, pane: pane) ?? false }
        store.phonePush = phonePush
        guard heldBook.onChange == nil else { return }
        heldBook.onChange = { [weak self] in
            guard let self else { return }
            originCatalogs.values.forEach { $0.activityPublisher.markDirty() }
            presentationHub.publishHeld(heldBook.heldPanes)
            startHeldSweep()
        }
        presentationHub.onHandBack = { [weak self] _, pane in self?.heldBook.handBack(pane: pane) }
        HeldQuestionKey.handBack = { [weak self] session, pane in
            guard let self else { return false }
            if heldBook.held.contains(where: { $0.pane == pane }) {
                heldBook.handBack(pane: pane)
                return true
            }
            // a pane shown from another Mac: that Mac's origin holds the question
            guard let session, let store = library.store(forSession: session.id),
                  let origin = store.originPanes([pane], of: session).first else { return false }
            return remoteClients[session.id]?.handBack(pane: origin) == true
        }
    }

    /// startHeldSweep runs the sweep while a question is held; the loop ends with the last hold, so an idle Mac polls
    /// nothing.
    func startHeldSweep() {
        guard heldQuestionSweep == nil, !heldBook.held.isEmpty else { return }
        heldQuestionSweep = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.heldSweepInterval)
                guard let self else { return }
                sweepHeldQuestions()
                if heldBook.held.isEmpty {
                    heldQuestionSweep = nil
                    return
                }
            }
        }
    }

    /// sweepHeldQuestions ends holds whose hook went quiet, and hands back any whose pane came into view, so waking,
    /// unlocking or touching the Mac with the pane on screen returns the question to Claude.
    func sweepHeldQuestions() {
        heldBook.sweep()
        guard !heldBook.held.isEmpty else { return }
        let phones = phonePaired()
        for hold in heldBook.held {
            let session = library.store(forSession: hold.session)?.session(withID: hold.session)
            if phones, let session, servesWindow(of: session), !paneInView(session, pane: hold.pane) { continue }
            heldBook.cancel(hold.ask.id)
        }
    }

    func makePhonePush() -> PhonePush {
        wired(PhonePush(book: .standard(), phones: AuthorizedPhones(file: HostIdentity.current().defaultKeysFile),
                        hostName: UpdateCheck.hostName, send: PhonePushRelay.sender()))
    }

    /// wired has `push` alert the paired phones for a pane the phone list could take over: the check a held question
    /// passes, read from the session's store, and no attached Mac reporting the pane in view. Nothing goes out while
    /// this Mac or an attached one is in use.
    func wired(_ push: PhonePush) -> PhonePush {
        push.held = heldBook
        push.away = { [weak self] in self.map { !$0.macInUse() && $0.presentationHub.viewerInUse() != true } ?? true }
        push.windowOf = { [weak self] id in self?.library.windowID(forSession: id) }
        push.paneQuiet = { [weak self] id, pane in
            guard let self, let store = library.store(forSession: id), let session = store.session(withID: id),
                  !presentationHub.viewed(session: id, pane: pane) else { return false }
            return store.mayHoldQuestion?(session, pane) == true
        }
        return push
    }

    func mayHoldQuestion(_ session: Session, pane: UUID) -> Bool {
        phonePaired() && servesWindow(of: session) && !paneInView(session, pane: pane)
    }

    /// paneInView is the pane shown on this Mac in use, or reported shown by an attached Mac.
    func paneInView(_ session: Session, pane: UUID) -> Bool {
        paneViewed(session, pane: pane) || presentationHub.viewed(session: session.id, pane: pane)
    }

    /// servesWindow is whether the phone list can reach `session`: the same check a catalog subscription makes.
    func servesWindow(of session: Session) -> Bool {
        guard let window = library.windowID(forSession: session.id) else { return false }
        return (try? library.originCatalogStore(window: window.uuidString, liveActive: originLiveActive()).get()) != nil
    }

    /// paneViewed is the pane shown while the Mac is in use: display awake, screen unlocked and input within
    /// `macIdleLimit`.
    func paneViewed(_ session: Session, pane: UUID) -> Bool {
        paneShown(session, pane: pane) && macInUse()
    }

    /// paneShown is the pane drawn in a window some of which is on screen, and not under the cover another device's
    /// lead puts on it; the leading device's own view report counts that pane. `showsOnScreen` alone stays true for a
    /// window under other windows or on another Space.
    func paneShown(_ session: Session, pane: UUID) -> Bool {
        let surface = session.paneIdentity == pane ? session.surface
            : session.splitPaneIdentity == pane ? session.splitSurface : nil
        guard let view = surface as? GhosttySurfaceView, view.showsOnScreen,
              view.window?.occlusionState.contains(.visible) == true else { return false }
        return !ZmxLeadBook.shared.covered(pane: pane)
    }

    static func readMacInUse() -> Bool {
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return false }
        let state = CGSessionCopyCurrentDictionary() as? [String: Any]
        guard state?["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
        guard let anyInput = CGEventType(rawValue: ~0) else { return true }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < macIdleLimit
    }
}
