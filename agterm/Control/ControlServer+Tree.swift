import agtermCore
import Foundation

extension ControlServer {
    /// Project a window's workspace tree into the wire `ControlTree`, marking the active session and the
    /// active workspace (`currentWorkspaceID`, what `--target active` resolves to — not necessarily the
    /// selected session's owner, since an empty or foreground-created workspace becomes current on its own).
    func buildTree(in store: AppStore) -> ControlTree {
        let shellBasename = ProcessInfo.processInfo.environment["SHELL"].map(CommandRestore.basename)
        let sessions = store.workspaces.flatMap(\.sessions)
        var leaders: [String: pid_t]?
        if ZmxForegroundRefreshPolicy.hasWrappedPane(in: sessions.filter { $0.remoteHost == nil }) {
            if let zmxClient {
                leaders = zmxClient.sessionLeaderPIDs()
                zmxForegroundResolver?.acceptLeaderSnapshot(leaders)
            } else {
                zmxForegroundResolver?.refreshIfNeeded()
            }
        }
        let attributions = liveAttributions(in: sessions, leaders: leaders)
        // the projected window owns its quick terminal; find its id by store identity to read the live
        // QuickTerminalController.isVisible (a nil controller — never opened, or tearing down — reads false).
        let windowID = library.windowID(for: store)
        // the window's dashboard controller (nil until WindowContentView registers it), read LIVE for the four
        // dashboard read-backs: the keyboard-driven dashboard bypasses the command path, so a cache goes stale.
        let dashboard = DashboardControllerRegistry.shared.controller(for: windowID)
        var tree = store.controlTree(
            paneForeground: { session in
                (session.surface as? GhosttySurfaceView).flatMap {
                    ForegroundProcess.running(for: $0, shellBasename: shellBasename,
                                              zmxResolver: zmxForegroundResolver)
                }
            },
            splitPaneForeground: { session in
                (session.splitSurface as? GhosttySurfaceView).flatMap {
                    ForegroundProcess.running(for: $0, shellBasename: shellBasename,
                                              zmxResolver: zmxForegroundResolver)
                }
            },
            liveAttribution: { attributions[$0]?.attribution },
            liveHostStale: { attributions[$0]?.staleHost == true },
            fontSize: { ($0.addressableSurface as? GhosttySurfaceView)?.currentFontSize() },
            splitFontSize: { ($0.splitSurface as? GhosttySurfaceView)?.currentFontSize() },
            scratchFontSize: { ($0.scratchSurface as? GhosttySurfaceView)?.currentFontSize() },
            // both are app-level facts now that the quick terminal is one detached panel, so every projected
            // window reports the same value for them rather than one of its own.
            quickVisible: { QuickTerminalController.shared.isVisible },
            zoomedSurface: {
                if QuickTerminalController.shared.isZoomed { return TerminalZoomTarget.quick.controlID }
                return windowID.flatMap { TerminalZoomRegistry.shared.controller(for: $0)?.target?.controlID }
            },
            // resolved through the projected window's registry entry on every tree build, and tree-only:
            // window.list is cache-backed, so mirroring a GUI-resolved pick there would go stale.
            pickPending: { windowID.flatMap { PickRegistry.shared.controller(for: $0)?.pending?.id } },
            askPending: { windowID.flatMap { PickRegistry.shared.controller(for: $0)?.pendingAsk?.id } }, // GUI asks only
            dashboardMembers: {
                guard let dashboard, dashboard.isOpen else { return nil }
                return dashboard.members.map(\.controlRef)
            },
            dashboardHighlighted: {
                guard let dashboard, dashboard.isOpen else { return nil }
                return dashboard.highlighted?.controlRef
            },
            dashboardFontSize: {
                guard let dashboard, dashboard.isOpen else { return nil }
                return dashboard.appliedFontSize
            },
            dashboardFontMode: {
                guard let dashboard, dashboard.isOpen else { return nil }
                switch dashboard.fontMode {
                case .auto: return "auto"
                case .fixed: return "fixed"
                case .untouched: return "untouched"
                }
            },
            app: identity,
            liveReset: liveResetReadback(), indexUnsaved: library.indexUnsaved,
            // the mirror the sidebars render from, so the read-back names what is on screen.
            flaggedLayout: GhosttyApp.shared.flaggedViewLayout,
            htmlZoom: HtmlOverlayRegistry.shared.zoom,
            linkOpenMode: settingsModel.settings.effectiveLinkOpenMode,
            sidebarDensity: GhosttyApp.shared.sidebarDensity,
            sidebarWorkspaceWeight: GhosttyApp.shared.sidebarWorkspaceWeight,
            viewerZoom: HtmlOverlayRegistry.shared.viewerZoom,
            pageMethods: { HtmlOverlayRegistry.shared.existingWeb($0)?.calls?.offered }
        )
        tree.remote = windowID.flatMap(library.remoteNode(for:))
        tree.catalogViewers = windowID.flatMap(originViewers)
        return tree
    }
}
