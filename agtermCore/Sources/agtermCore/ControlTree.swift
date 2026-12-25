import Foundation

/// The whole workspace tree, the payload of a `tree` response.
public struct ControlTree: Codable, Sendable, Equatable {
    public let workspaces: [ControlWorkspaceNode]
    /// Milliseconds since the last user input in the projected window; nil/omitted before any activity. A
    /// LIVE, continuously-growing delta — `tree`-only, since the tree is built fresh per request on the main
    /// actor while cache-served `window.list` would freeze it between commands. The auto-follow idle metric.
    public let idleMs: Int?
    /// The window's auto-follow-blocked timeout in milliseconds, or nil when the feature is disabled
    /// (omitted from the JSON). The read side of the GUI-only Auto-follow setting.
    public let autoFollowMs: Int?
    /// Whether the projected window's attention navigation also stops on `active` sessions. Always populated
    /// by the app, optional for version skew. The read side of a GUI-only setting with no control setter.
    public let attentionIncludesActive: Bool?
    /// Whether the projected window's GUI attention navigation walks every open window. `session.go`
    /// stays window-scoped either way. Always populated by the app, optional for version skew.
    public let attentionNavigationAcrossWindows: Bool?
    /// Whether the projected window's sidebar is visible. LIVE, built fresh from the window's store per
    /// request — the read side of the write-only `sidebar` command. Always present on a `tree` response (the
    /// producer passes a non-optional `Bool`), unlike `idleMs`/`autoFollowMs`; the `window.list` copy omits
    /// it for a closed window.
    public let sidebarVisible: Bool?
    /// The projected window's sidebar VIEW mode — `SidebarMode.rawValue` (`tree` = the workspace tree,
    /// `flagged` = the flagged working-set view). LIVE and always populated on an app-produced `tree`;
    /// optional at the protocol level (like the other `tree` fields) for version skew. The read side of the
    /// write-only `sidebar.mode`. `tree`-only, as every field below is: a GUI toggle bypasses the command
    /// path, so a cached `window.list` copy would go stale.
    public let sidebarMode: String?
    /// How the flagged view arranges its sessions — `FlaggedViewLayout.rawValue` (`flat` | `plain` | `tree`). APP-WIDE,
    /// so every window's `tree` reports the same value, and reported under the ordinary tree too, where it
    /// is dormant. The read side of `sidebar.flagged-layout` and a term of the workspace-row visibility
    /// predicate on `ControlWorkspaceNode.focused`.
    public let sidebarFlaggedLayout: String?
    /// sidebarDensity is the app-wide row spacing, `SidebarDensity.rawValue` (`default` | `compact`), the same on
    /// every window's `tree`. The read side of `sidebar.density`.
    public let sidebarDensity: String?
    /// sidebarWorkspaceWeight is the app-wide `SidebarWorkspaceWeight.rawValue` (`light` … `bold`), the
    /// read side of `sidebar.workspace-weight`.
    public let sidebarWorkspaceWeight: String?
    /// flaggedOrder is the window's saved flagged order as session ids, the flat and plain rows' order and the
    /// read side of `session.flag move`; omitted when nothing is flagged.
    public let flaggedOrder: [String]?
    /// sidebarSelection is the sessions selected in the window's sidebar as ids in row order: the active one alone,
    /// or a multi-selection. A session in a folded workspace is listed though its row is not on screen; nil from
    /// agterm-server, which has no sidebar, and from an older app.
    public let sidebarSelection: [String]?
    /// Where a clicked web link from terminal output opens: `LinkOpenMode.rawValue` (`browser` | `overlay` |
    /// `overlay95` | `overlay75` | `overlay50`), the effective value, so the default reads `browser`. APP-WIDE, the read side of `browser.links`; nil
    /// in a host-produced tree and from an older server.
    public let linkOpenMode: String?
    /// The projected window's sidebar divider position in points - the read side of `sidebar.width`, and the
    /// only place it is reported. LIVE and `tree`-only, like every field below and like `sidebarMode`: the
    /// tree is the live per-window read surface, and nothing needs width discovery ACROSS windows, which is
    /// the only thing the cached `window.list` copy would add.
    public let sidebarWidth: Double?
    /// sidebarPanel is the window's HTML page docked above the sidebar footer, omitted when it has none; `tree` only.
    public let sidebarPanel: ControlSidebarPanelNode?
    /// activeProjection names the projection the sidebar shows in place of the workspace tree, omitted when none is;
    /// `sidebarMode` stays `tree` under it. The read side of `sidebar.projection.show`.
    public let activeProjection: String?
    /// projections are the window's projections by name with their live members, omitted when it has none.
    public let projections: [ControlSidebarProjectionNode]?
    /// Whether the projected window's workspace focus FILTER is applied — the flag half of the focus set,
    /// whose member half is each workspace node's `focused`. Only ONE term of the row-visibility predicate;
    /// see `focused`. LIVE and `tree`-only (the bottom-bar toggle and the row menu flip it outside the
    /// command path). The read side of the write-only `workspace.filter`. nil in a host-produced tree that
    /// projects no window.
    public let workspaceFilter: Bool?
    /// Whether the projected window's quick terminal is visible. LIVE, resolved app-side per request from the
    /// window's `QuickTerminalController`, so the `quick` toggle can be made idempotent. The read side of the
    /// write-only `quick` command; `tree`-only (the GUI ⌃` toggle). nil in a host-produced tree with no app
    /// closure.
    public let quickVisible: Bool?
    /// The control id of the surface terminal zoom fills the projected window with —
    /// `surface:<session-id>:<kind>`, or `quick` for the quick terminal — nil/omitted when nothing is zoomed.
    /// LIVE, resolved app-side per request from the window's `TerminalZoomController`: the read side of the
    /// write-only `surface.zoom`; `tree`-only.
    public let zoomedSurface: String?
    /// The open dashboard's cells as pane refs in grid order (`<session-uuid>:left` primary,
    /// `<session-uuid>:right` split), so a split session appears as TWO refs; nil/omitted with no dashboard.
    /// LIVE, resolved app-side per request from the projected window's `DashboardController` — the read side
    /// of the write-only `dashboard` command; `tree`-only. nil in a host-produced tree with no app closure.
    public let dashboardMembers: [String]?
    /// The pane ref (`<session-uuid>:left`/`:right`) of the dashboard's highlighted cell — the one Enter jumps
    /// into, focusing that exact pane; nil/omitted with no dashboard. LIVE from the window's
    /// `DashboardController`, the read side of the keyboard highlight nav.
    public let dashboardHighlighted: String?
    /// The absolute font size in points applied to the dashboard cells; nil/omitted with no dashboard OR an
    /// untouched font (the members keep their own size). LIVE from the window's `DashboardController`, the
    /// read side of `dashboard --font-size`/`--auto-size`.
    public let dashboardFontSize: Double?
    /// The dashboard's font mode — `auto` (`--auto-size`), `fixed` (`--font-size`), `untouched`; nil/omitted
    /// with no dashboard. LIVE from the window's `DashboardController`, the read side of the font flags.
    public let dashboardFontMode: String?
    /// The id of the picker currently awaiting a choice, or nil when no picker is open.
    public let pickPending: String?
    /// The pending GUI ask; terminal asks are exposed on their session nodes.
    public let askPending: String?
    /// The app serving this socket. Constant rather than live like every field above it, and present so an
    /// agent already reading the tree gets its version floor without a second round-trip; `version` answers
    /// the same question for a caller that has no tree, no window, and no JSON parser.
    public let app: AppIdentity?
    /// remote is the server a remote window mirrors and its connection; nil/omitted for a local window.
    public var remote: ControlRemoteWindow?
    /// catalogViewers is how many Macs mirror the projected window as a remote window, omitted at none.
    public var catalogViewers: Int?
    /// The Live sessions reset state: app-global like `app`, omitted when nothing is pending and no launch
    /// has consumed a marker. The read side of `zmx.reset`.
    public let liveReset: ControlLiveResetReadback?
    /// indexUnsaved is true while the last `windows.json` write failed, omitted otherwise. App-global like
    /// `app`.
    public let indexUnsaved: Bool?
    /// snapshotUnsaved is true after this window's AppStore save fails until its next successful save,
    /// omitted otherwise. Per window, unlike `indexUnsaved`.
    public let snapshotUnsaved: Bool?
    /// canGoBack and canGoForward say whether `session.go --to back|forward` has a reachable target in the
    /// projected window's history. LIVE; nil from agterm-server, which serves no history navigation, and from an
    /// older app.
    public let canGoBack: Bool?
    public let canGoForward: Bool?
    /// snoozeWakeMode is the wake mode a snooze naming none takes here (`never`, `while-blocked`, `on-blocked`), the read
    /// side of Settings ▸ Notifications.
    public let snoozeWakeMode: String?

    public init(workspaces: [ControlWorkspaceNode], idleMs: Int? = nil, autoFollowMs: Int? = nil,
                attentionIncludesActive: Bool? = nil, attentionNavigationAcrossWindows: Bool? = nil,
                sidebarVisible: Bool? = nil, sidebarMode: String? = nil, sidebarFlaggedLayout: String? = nil,
                flaggedOrder: [String]? = nil, sidebarWidth: Double? = nil, workspaceFilter: Bool? = nil,
                quickVisible: Bool? = nil,
                zoomedSurface: String? = nil, dashboardMembers: [String]? = nil,
                dashboardHighlighted: String? = nil, dashboardFontSize: Double? = nil,
                dashboardFontMode: String? = nil, pickPending: String? = nil, askPending: String? = nil,
                app: AppIdentity? = nil, liveReset: ControlLiveResetReadback? = nil,
                indexUnsaved: Bool? = nil, snapshotUnsaved: Bool? = nil, linkOpenMode: String? = nil,
                sidebarDensity: String? = nil, sidebarWorkspaceWeight: String? = nil, canGoBack: Bool? = nil,
                canGoForward: Bool? = nil, sidebarPanel: ControlSidebarPanelNode? = nil, snoozeWakeMode: String? = nil,
                activeProjection: String? = nil, projections: [ControlSidebarProjectionNode]? = nil,
                sidebarSelection: [String]? = nil) {
        self.workspaces = workspaces
        self.activeProjection = activeProjection
        self.projections = projections
        self.sidebarSelection = sidebarSelection
        self.snoozeWakeMode = snoozeWakeMode
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.snapshotUnsaved = snapshotUnsaved
        self.sidebarDensity = sidebarDensity
        self.sidebarWorkspaceWeight = sidebarWorkspaceWeight
        self.linkOpenMode = linkOpenMode
        self.liveReset = liveReset
        self.indexUnsaved = indexUnsaved
        self.idleMs = idleMs
        self.autoFollowMs = autoFollowMs
        self.attentionIncludesActive = attentionIncludesActive
        self.attentionNavigationAcrossWindows = attentionNavigationAcrossWindows
        self.sidebarVisible = sidebarVisible
        self.sidebarMode = sidebarMode
        self.sidebarFlaggedLayout = sidebarFlaggedLayout
        self.flaggedOrder = flaggedOrder
        self.sidebarWidth = sidebarWidth
        self.sidebarPanel = sidebarPanel
        self.workspaceFilter = workspaceFilter
        self.quickVisible = quickVisible
        self.zoomedSurface = zoomedSurface
        self.dashboardMembers = dashboardMembers
        self.dashboardHighlighted = dashboardHighlighted
        self.dashboardFontSize = dashboardFontSize
        self.dashboardFontMode = dashboardFontMode
        self.pickPending = pickPending
        self.askPending = askPending
        self.app = app
    }
}

/// ControlSidebarProjectionNode is one of a window's sidebar projections as `tree` reports it.
public struct ControlSidebarProjectionNode: Codable, Sendable, Equatable {
    public let name: String
    /// sessions are the members this window holds, in tree order.
    public let sessions: [String]

    public init(name: String, sessions: [String]) {
        self.name = name
        self.sessions = sessions
    }
}
