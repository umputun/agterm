import Foundation

// osc 9;4 gets no live frame, the pane's bytes already carrying it to a viewer's own terminal; the snapshot lists it
extension AppStore {
    /// publishProgressWrite sends `slot`'s entry as the write left it, a clear included, under the identity the layout
    /// names. A write that landed under another token, as an ordinary scratch beside a saved daemon does, stays local.
    func publishProgressWrite(token: String, slot: TerminalZoomSurface, session: Session, now: Date) {
        guard let hub = presentationHub, let identity = mirroredIdentity(of: slot, in: session),
              identity.uuidString == token else { return }
        let progress = presentationProgress(identity, now: now)
            ?? PresentationProgress(pane: identity, state: nil, percent: nil, remaining: 0)
        hub.publish(.progress(progress), session: session.id)
    }

    /// presentationProgress lists the session's panes holding a report, whoever wrote it, for a viewer's snapshot.
    func presentationProgress(of session: Session, now: Date) -> [PresentationProgress] {
        [TerminalZoomSurface.primary, .split, .scratch].compactMap { mirroredIdentity(of: $0, in: session) }
            .compactMap { presentationProgress($0, now: now) }
    }

    /// applyRemoteProgress applies an origin's write or snapshot entry to the pane mapped to it, before its surface
    /// exists too. A pane with no current slot here drops it, as do a report this build cannot read and an update for
    /// a terminal held at its exit prompt; the origin's remaining lifetime is capped at this Mac's.
    public func applyRemoteProgress(_ progress: PresentationProgress, forSession id: UUID, now: Date = Date()) {
        guard let session = session(withID: id), session.remotePresentation != nil,
              let slot = mirroredSlot(progress.pane, in: session), let token = session.progressToken(of: slot) else { return }
        guard let state = progress.state else { return clearProgress(token: token, reason: .remove) }
        let lifetime = min(progress.remaining, ProgressBook.lifetime)
        guard lifetime > 0, slot.surface(in: session)?.childExitHeld != true,
              let report = PaneProgress(mirroredState: state, percent: progress.percent) else { return }
        recordProgress(report, token: token, session: session, now: now, lifetime: lifetime)
    }

    private func mirroredIdentity(of slot: TerminalZoomSurface, in session: Session) -> UUID? {
        guard session.remoteHost == nil else { return nil }
        switch slot {
        case .primary: return session.terminalIdentity
        case .split: return session.hasSplit ? session.splitPaneIdentity : nil
        case .scratch: return session.localScratchIdentity
        case .overlay, .overlayLeft, .overlayRight, .overlayScratch: return nil
        }
    }

    private func presentationProgress(_ identity: UUID, now: Date) -> PresentationProgress? {
        guard let current = progressBook.current(identity.uuidString) else { return nil }
        return PresentationProgress(pane: identity, state: current.progress.state.rawValue, percent: current.progress.percent,
                                    remaining: max(0, current.deadline.timeIntervalSince(now)))
    }

    // a binding keeps the mapping of a pane closed here, so the mapped identity must still hold a slot
    private func mirroredSlot(_ pane: UUID, in session: Session) -> TerminalZoomSurface? {
        if pane == session.originScratch { return .scratch }
        guard let local = session.remotePresentation?.binding.localPane(forRemote: pane) else { return nil }
        if local == session.terminalIdentity { return .primary }
        return session.hasSplit && local == session.splitPaneIdentity ? .split : nil
    }
}
