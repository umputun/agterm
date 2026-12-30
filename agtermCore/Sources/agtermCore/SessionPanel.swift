import Foundation

/// SessionPanel is the session-wide overlay slot showing another session's panes, each through a second zmx
/// attachment of its own; the shown session keeps its surfaces.
public struct SessionPanel: Equatable, Sendable {
    public struct Pane: Equatable, Sendable, Identifiable {
        /// id is this attachment's own lead identity, kept when the pane attaches again and never the shown pane's.
        public let id: UUID
        /// sourcePane is the shown pane's identity on this Mac, or on the origin for a panel handed to another Mac.
        public let sourcePane: UUID
        public let source: PanelSource
        /// hostRevision changes when a re-attach replaces the pane's terminal, so its view mounts the new one.
        public internal(set) var hostRevision = 0

        public init(id: UUID = UUID(), sourcePane: UUID, source: PanelSource) {
            self.id = id
            self.sourcePane = sourcePane
            self.source = source
        }
    }

    /// HandOver is what the origin that handed the panel to this Mac says of the shown session. That session is not looked
    /// up here: a server window's rows reuse its ids.
    public struct HandOver: Equatable, Sendable {
        public private(set) var state: PresentationPanelState
        /// handedBack are the held panes whose key was already spent here, until the origin drops them from `state`.
        private var handedBack: Set<UUID> = []

        init(state: PresentationPanelState) { self.state = state.sanitized }

        mutating func update(_ state: PresentationPanelState) {
            self.state = state.sanitized
            handedBack.formIntersection(state.held)
        }

        mutating func takeHeld(_ pane: UUID) -> Bool {
            state.held.contains(pane) && handedBack.insert(pane).inserted
        }
    }

    /// defaultSizePercent keeps a panel opened with no size floating.
    public static let defaultSizePercent = 95

    public let session: UUID
    public let name: String
    public var titleBar = false
    public internal(set) var panes: [Pane]
    public let axis: SplitAxis
    public var ratio: Double
    public var secondFocused: Bool
    /// handOver is set on a panel another host opened here.
    public internal(set) var handOver: HandOver?

    public init(session: UUID, name: String, panes: [Pane], axis: SplitAxis, ratio: Double, secondFocused: Bool) {
        self.session = session
        self.name = name
        self.panes = panes
        self.axis = axis
        self.ratio = AppStore.clampSplitRatio(ratio)
        self.secondFocused = secondFocused && panes.count > 1
    }
}

public enum PanelSource: Equatable, Sendable {
    case local(daemon: String)
    /// row is the session on this Mac whose host runs the daemon.
    case remote(row: UUID, origin: RemoteBinding.Origin, daemon: String)

    public var remoteRow: UUID? {
        if case .remote(let row, _, _) = self { row } else { nil }
    }
}

extension Session {
    public var focusedOverlaySurface: (any TerminalSurface)? {
        sessionPanel?.secondFocused == true ? overlaySplitSurface : overlaySurface
    }

    /// subscript is panel pane `id`'s terminal, nil until its view builds one; setting it after that pane left does nothing.
    public subscript(panelPane id: UUID) -> (any TerminalSurface)? {
        get { panelIndex(id).flatMap { $0 == 0 ? overlaySurface : overlaySplitSurface } }
        set {
            guard let index = panelIndex(id) else { return }
            if index == 0 { overlaySurface = newValue } else { overlaySplitSurface = newValue }
        }
    }

    public func replacePanelSurface(_ id: UUID, with surface: any TerminalSurface) {
        guard let index = panelIndex(id) else { return }
        self[panelPane: id] = surface
        sessionPanel?.panes[index].hostRevision += 1
    }

    /// visiblePanel is the panel covering the session now, whose panes the pane commands and keys act on.
    public var visiblePanel: SessionPanel? { programOverlayVisible ? sessionPanel : nil }

    /// panelRatio is the panel divider's place; setting it with no panel does nothing.
    public var panelRatio: Double? {
        get { sessionPanel?.ratio }
        set {
            guard let newValue, newValue != sessionPanel?.ratio else { return }
            sessionPanel?.ratio = newValue
        }
    }

    /// sessionOverlayHolds is whether `surface` is a terminal of the session-wide slot, either pane of a panel included.
    public func sessionOverlayHolds(_ surface: any TerminalSurface) -> Bool {
        overlaySurface === surface || overlaySplitSurface === surface
    }

    public func panelIndex(_ id: UUID) -> Int? { sessionPanel?.panes.firstIndex { $0.id == id } }

    /// discardSessionPanel drops the panel and its second surface; the slot's own teardown takes the first one.
    func discardSessionPanel() {
        guard let panel = sessionPanel else { return }
        sessionPanel = nil
        overlaySplitSurface?.teardown()
        overlaySplitSurface = nil
        for pane in panel.panes { endPanelPane(pane) }
        onPanelPaneEnded = nil
    }

    fileprivate func endPanelPane(_ pane: SessionPanel.Pane) {
        ZmxLeadBook.shared.forget(pane: pane.id)
        onPanelPaneEnded?(pane)
    }
}

extension AppStore {
    /// panel is what a panel showing `id` attaches to: the panes the session itself shows, or nil when one of them is
    /// not running in zmx, or not attached here for a session of another host.
    public func panel(showing id: UUID) -> SessionPanel? {
        guard let session = session(withID: id), session.content == .terminal, !session.ended else { return nil }
        var panes: [SessionPanel.Pane] = []
        for role in session.renderedPanes {
            guard let identity = role == .left ? session.paneIdentity : session.splitPaneIdentity,
                  let source = panelSource(of: identity, surface: role == .left ? session.surface : session.splitSurface, in: session)
            else { return nil }
            panes.append(SessionPanel.Pane(sourcePane: identity, source: source))
        }
        guard !panes.isEmpty else { return nil }
        return SessionPanel(session: id, name: session.displayName, panes: panes, axis: session.splitAxis,
                            ratio: session.splitRatio ?? Self.splitRatioDefault, secondFocused: session.splitFocused)
    }

    private func panelSource(of pane: UUID, surface: (any TerminalSurface)?, in session: Session) -> PanelSource? {
        if session.locallyManagedPaneIdentities.contains(pane) {
            guard surface?.backedByZmx != false, case .running = daemonProbe?(pane) else { return nil }
            return .local(daemon: ZmxSupport.daemonName(for: pane))
        }
        // a daemon its host has not started yet would be created by the attach, ending the host's own new pane
        guard let binding = session.remotePresentation?.binding, let origin = binding.origin,
              let daemon = binding.daemon(forLocalPane: pane), ZmxLeadBook.shared.role(pane: pane) != nil,
              !ZmxLeadBook.shared.awaitsDaemon(pane: pane), !RemoteReconnectBook.shared.waiting(pane: pane),
              !RemoteEndBook.shared.ended(pane: pane), !session.catalogPaneHeld(pane) else { return nil }
        return .remote(row: session.id, origin: origin, daemon: daemon)
    }

    /// openSessionPanel puts `panel` in `sessionID`'s session-wide slot, under `openOverlay`'s rules for it.
    @discardableResult
    public func openSessionPanel(_ sessionID: UUID, panel: SessionPanel, sizePercent: Int,
                                 points: OverlayPointSize = OverlayPointSize()) -> Bool {
        guard !panel.panes.isEmpty, panel.session != sessionID,
              openOverlay(sessionID, command: "", sizePercent: sizePercent, points: points) else { return false }
        let session = session(withID: sessionID)
        session?.overlayCommand = nil
        session?.sessionPanel = panel
        return true
    }

    /// panelPaneEnded takes the pane showing `surface` out of the panel and closes the panel with its last one. An exit
    /// of a surface its pane no longer holds changes nothing.
    public func panelPaneEnded(_ surface: any TerminalSurface, in sessionID: UUID) {
        guard let session = session(withID: sessionID), let panel = session.sessionPanel,
              let index = [session.overlaySurface, session.overlaySplitSurface].firstIndex(where: { $0 === surface }),
              panel.panes.indices.contains(index) else { return }
        guard panel.panes.count > 1 else {
            closeOverlay(sessionID)
            return
        }
        let remaining = index == 0 ? session.overlaySplitSurface : session.overlaySurface
        session.overlaySurface = remaining
        session.overlaySplitSurface = nil
        session.sessionPanel?.panes.remove(at: index)
        session.sessionPanel?.secondFocused = false
        surface.teardown()
        session.endPanelPane(panel.panes[index])
        scheduleTreeChanged()
    }

    /// closePanels closes the panels here attached through `row`, whose host they would keep leading after the row went.
    func closePanels(through row: UUID) {
        for session in workspaces.flatMap(\.sessions)
        where session.sessionPanel?.panes.contains(where: { $0.source.remoteRow == row }) == true {
            closeOverlay(session.id)
        }
    }
}
