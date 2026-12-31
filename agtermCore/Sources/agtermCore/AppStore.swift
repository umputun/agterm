import Foundation
import Observation

/// A relative step through the flattened session list for keyboard navigation. `next`/`previous` step one
/// and wrap. The visible variants skip sessions inside folded groups. `first`/`last` jump to a tree end.
/// `nextAttention`/`previousAttention` step (wrapping) through
/// only the sessions needing attention — status `blocked` or `completed`, plus `active` under
/// `AppStore.attentionIncludesActive`. `position` jumps to a 1-based place in that list and never wraps.
/// `back`/`forward` step the window's `navigationHistory` instead of the list.
public enum SessionNavigation: Sendable, Hashable {
    case next, previous, nextVisible, previousVisible, first, last, nextAttention, previousAttention, back, forward
    case position(Int)
}

extension SessionNavigation {
    /// Maps a control-channel direction string to a case, nil for an unknown one. Both `prev` (the CLI's
    /// spelling) and `previous` are accepted; a positive integer is a `position`.
    public init?(wire: String) {
        if let position = Int(wire) {
            guard position >= 1 else { return nil }
            self = .position(position)
            return
        }
        switch wire {
        case "next": self = .next
        case "prev", "previous": self = .previous
        case "first": self = .first
        case "last": self = .last
        case "next-visible": self = .nextVisible
        case "prev-visible", "previous-visible": self = .previousVisible
        case "next-attention": self = .nextAttention
        case "prev-attention", "previous-attention": self = .previousAttention
        case "back": self = .back
        case "forward": self = .forward
        default: return nil
        }
    }
}

/// A relative step through the visible workspace list. Only `next`/`previous`: a workspace carries no
/// attention state, and wrapping already reaches both ends.
public enum WorkspaceNavigation: Sendable { case next, previous }

/// What one workspace step landed on. The indicator is the selected session's, captured BEFORE an
/// `autoReset` status cleared, which is what lets the GUI route pane reveal exactly as session nav does
/// (`AppActions.revealActiveBlockedPane`); nil for an empty workspace or when `selectSession` returns none.
public struct WorkspaceStep: Sendable {
    public let workspaceID: UUID
    public let indicator: AgentIndicator?
}

extension WorkspaceNavigation {
    /// Maps a control-channel direction string to a case, nil for unknown. Both spellings of previous.
    public init?(wire: String) {
        switch wire {
        case "next": self = .next
        case "prev", "previous": self = .previous
        default: return nil
        }
    }
}

/// The whole app state: the workspace tree and the current selection. `@Observable @MainActor` so views
/// observe mutations and all model access is main-actor isolated (implicitly `Sendable` via isolation).
/// Selection is one `Session.ID?` — workspace rows are non-selectable headers, so the workspace is derived.
@Observable
@MainActor
public final class AppStore {
    public var workspaces: [Workspace]
    /// A CHANGE here drops `freshWorkspaceID`: close, workspace removal, pending-close undo and Reopen
    /// Closed Item all reselect by assigning directly, so centralizing it is what keeps a fresh workspace
    /// from outliving a selection made outside `selectSession`. A same-value write must not, because
    /// reselecting the already-active session is what `navigateSession` with one visible session and
    /// `overlay open --follow` both do, and neither moves the user. `restore(from:)` clears explicitly —
    /// it reloads state rather than selecting.
    public var selectedSessionID: UUID? {
        didSet {
            // any selection, of the same session too, ends a `reveals: false` open; a reload or another Mac's change
            // selects nothing, so it keeps it
            if !restoringSelection { unrevealedSelection = nil }
            guard selectedSessionID != oldValue else { return }
            freshWorkspaceID = nil
            if !restoringSelection {
                let now = Date()
                for id in [oldValue, selectedSessionID].compactMap({ $0 }) { session(withID: id)?.lastSelectedAt = now }
            }
            emitSessionSelected(previous: oldValue)
            // undo and reopen bypass selectSession; a reload, another Mac's change and the server's
            // headless store move no selection anyone is looking at
            if !restoringSelection && !headless { clearAutoResetIndicator(oldValue) }
        }
    }

    /// restoringSelection is true while `restore(from:)` or `preservingSelection` runs: a reload or another Mac's
    /// change is not a selection here.
    var restoringSelection = false
    /// statusBatchNeedsSave is nil outside `batchStatusChanges`; inside, whether a saved completion changed.
    @ObservationIgnored var statusBatchNeedsSave: Bool?

    /// unrevealedSelection is the session an `openSession(reveals: false)` selected, with its `parentMoves` then.
    var unrevealedSelection: (session: UUID, parentMoves: Int)?

    /// Transient sidebar multi-selection, not persisted — `selectedSessionID` stays the durable active target.
    var sidebarSelectionRaw: [UUID] = []

    /// Whether this window's sidebar is shown; per-window state persisted in `Snapshot`. The custom split
    /// owns visibility, so toolbar, View menu, palette and the `sidebar` command all flip this one flag.
    public var sidebarVisible = true

    /// Which view this window's sidebar renders: the tree or the flagged working set. Per-window state
    /// in `Snapshot`, flipped via `setSidebarMode(_:)` (bottom bar, View menu, palette, `sidebar.mode`).
    public var sidebarMode: SidebarMode = .tree

    /// sidebarProjections are this window's caller-supplied session sets by name (`AppStore+Projection`); in memory only.
    public internal(set) var sidebarProjections: [String: Set<UUID>] = [:]
    /// activeProjection names the projection the sidebar shows, nil for the mode's own view. `sidebarMode` stays `.tree`
    /// underneath it, so a save while one is shown restores Workspaces.
    public internal(set) var activeProjection: String?

    /// sidebarPanel is this window's page docked above the sidebar footer, nil with none (`AppStore+Sidebar`).
    public internal(set) var sidebarPanel: SidebarPanel?
    /// sidebarPanelReleased is set once the window's teardown freed the panel's page; the view then builds no page.
    public internal(set) var sidebarPanelReleased = false

    /// flaggedOrder is the flagged working set's saved order, which the flat and plain layouts render;
    /// `Session.flagged` stays the membership. An id parked in a pending close keeps its slot.
    public internal(set) var flaggedOrder: [UUID] = []

    /// flaggedLayout mirrors the app-wide flagged layout per store, so navigation follows the order the view
    /// shows. `WindowLibrary` sets it before restore; not persisted.
    @ObservationIgnored public internal(set) var flaggedLayout: FlaggedViewLayout = .flat

    /// The workspaces marked for the sidebar focus filter — the working set the tree renders when
    /// `focusEnabled` is on (see `visibleWorkspaces`). Per-window state in `Snapshot`; orthogonal to
    /// `sidebarMode` (flagged mode ignores focus). Mutated via `setFocusedWorkspace(_:)`/
    /// `setFocusMembership(_:member:)` by the row menu, View menu, palette and `workspace.focus`; a member is
    /// pruned when its workspace is removed. `internal(set)`, so no app-target line breaks the invariant below.
    public internal(set) var focusedWorkspaceIDs: Set<UUID> = []

    /// Whether the focus filter applies, so a hand-curated set survives being switched off. Per-window state
    /// in `Snapshot`, `internal(set)` like the set above. Enabled with an EMPTY set is unrepresentable, which
    /// makes the FILTER-ON half of the control row-visibility read-back (`ControlWorkspaceNode.focused`)
    /// exact — an applied filter always has at least one visible member; the filter-OFF half
    /// (`visibleWorkspaces` returning the whole tree) is outside the invariant. Three guards hold it:
    /// `setFocusEnabled(true)` no-ops on an empty set (matching the bottom-bar toggle, disabled in exactly
    /// that state), `setFocusMembership`/`dropFocusMember` disable as the set empties, and
    /// `restoreFocus(from:)` prunes ids absent from the restored tree, disabling when that empties it. Driven
    /// by the bottom-bar `focus-filter-toggle`, View ▸ Toggle Workspace Filter,
    /// `Action.toggleWorkspaceFilter`, and `workspace.filter`.
    public internal(set) var focusEnabled = false

    /// Sidebar width in points, persisted per window; drag and `sidebar.width` write it.
    public var sidebarWidth: Double = AppStore.sidebarWidthDefault

    /// Bounds shared by drag, `sidebar.width`, and `restore()` through `clampSidebarWidth`.
    public static let sidebarWidthDefault: Double = 220
    public static let sidebarWidthMin: Double = 160
    public static let sidebarWidthMax: Double = 560

    /// The persisted split-divider primary-pane fraction bounds: live capture skips degenerate extremes outside
    /// this range and `restore()` clamps to it, so the on-disk ratio is always within bounds.
    public nonisolated static let splitRatioMin: Double = 0.05
    public nonisolated static let splitRatioMax: Double = 0.95
    /// The even split a never-moved divider renders at; the base for a relative
    /// `session.resize` while `Session.splitRatio` is nil.
    public static let splitRatioDefault: Double = 0.5

    /// Most-recently-selected session ids, front = current; drives the Ctrl-Tab switcher (`items[1]` is the
    /// previous). `@ObservationIgnored`, read imperatively; persisted so the order survives a relaunch.
    @ObservationIgnored public internal(set) var sessionRecency = RecencyStack<UUID>()

    /// The window's Back/Forward history; in memory only, and observed so the menu and buttons follow it.
    public internal(set) var navigationHistory = NavigationHistory()
    /// The latest undoable session/workspace close; the hidden items live in `pendingCloseRecords`, this
    /// observed summary is the host-free state the app target presents.
    public var pendingCloseSummary: PendingCloseSummary?

    /// progressBook holds each terminal's OSC 9;4 report; ephemeral, see `AppStore+Progress`.
    let progressBook = ProgressBook()
    @ObservationIgnored let progressTicker = Debouncer()
    @ObservationIgnored var progressTickAt: Date?
    @ObservationIgnored var progressNow: () -> Date = Date.init

    /// snoozeClock is the time the snooze predicates compare against, advanced by `sweepSnoozes`; observed so a
    /// return time that passes redraws every view reading visibility, mirrored rows included.
    var snoozeClock = Date()
    /// snoozeHeldSessionID keeps the selected session visible when something other than the user hid it (an episode
    /// ending, a close, a move), until the user leaves it; local to this viewer, never sent to the origin.
    var snoozeHeldSessionID: UUID?
    /// snoozeWakeDefault is the mode a snooze takes when the request names none (`AppSettings.snoozeWakeMode`).
    @ObservationIgnored public var snoozeWakeDefault: SnoozeWakeMode = .quiet
    /// onSnoozeHeld runs for each session whose delivery a change newly held, so the host clears its delivered banners.
    @ObservationIgnored public var onSnoozeHeld: ((UUID) -> Void)?
    @ObservationIgnored let snoozeTicker = Debouncer()
    @ObservationIgnored var snoozeNow: () -> Date = Date.init
    /// snoozeEpisodeKept is set while a dropped stream withdraws the status it showed, which ends no wait.
    @ObservationIgnored var snoozeEpisodeKept = false

    @ObservationIgnored var pendingCloseRecords: [UUID: PendingCloseRecord] = [:]
    @ObservationIgnored var pendingCloseOrder: [UUID] = []
    @ObservationIgnored var pendingCloseTasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored let persistence: PersistenceStore
    /// catalogOperations is the operation table of the catalog this store serves, written in every save; nil before its first operation.
    @ObservationIgnored public var catalogOperations: CatalogOperationTable?
    /// catalogMirrored is set once a remote window's store holds its first catalog and its saved view; until then that saved view is kept.
    @ObservationIgnored public internal(set) var catalogMirrored = false
    /// catalogState is a remote window's connection to its server, nil for a local window. Observed: the window
    /// strip draws it.
    public internal(set) var catalogState: RemoteCatalogMirror.State?
    /// catalogPaused is set while a remote window's pool holds new logins after the SSH agent refused one. Observed: the
    /// window strip and the rows' notices draw it.
    public internal(set) var catalogPaused = false
    /// remoteActions sends a remote window's structural actions to its server; nil for a local window, whose actions
    /// change this store directly.
    @ObservationIgnored public weak var remoteActions: RemoteCatalogActions?
    /// catalogDetachedSessions and catalogDetachedWorkspaces are what a remote window hides and leaves running on its
    /// server; empty for a local window.
    public internal(set) var catalogDetachedSessions: Set<UUID> = []
    public internal(set) var catalogDetachedWorkspaces: Set<UUID> = []
    /// catalogHiddenViews keeps the view of each row a detach hides, so it comes back on reattach and is saved meanwhile.
    @ObservationIgnored var catalogHiddenViews: [UUID: RemoteWindowViewState.SessionView] = [:]
    /// catalogHiddenCollapsed and catalogHiddenFocus keep whether each workspace a detach hides was collapsed or focused.
    @ObservationIgnored var catalogHiddenCollapsed: [UUID: Bool] = [:]
    @ObservationIgnored var catalogHiddenFocus: Set<UUID> = []
    /// snapshotDidSave runs after each snapshot write that landed.
    @ObservationIgnored let snapshotDidSave: (() -> Void)?
    /// snapshotUnsaved is true from a failed snapshot write until the next one that lands.
    @ObservationIgnored public internal(set) var snapshotUnsaved = false
    @ObservationIgnored let recentClosedStore: RecentClosedStore?
    @ObservationIgnored var recentClosedDidChange: (() -> Void)?
    /// windowID is the window whose tree this is, nil outside a window library.
    @ObservationIgnored public internal(set) var windowID: UUID?
    @ObservationIgnored let controlEventSink: ((ControlEventDraft) -> Void)?
    /// The settled selected-pane identity per session that `pane.focused` diffs against.
    @ObservationIgnored var paneFocusBaseline: [UUID: UUID] = [:]
    @ObservationIgnored let paneFocusDebouncer = Debouncer()
    /// Where this store publishes a session's presentation state for attached viewers. One hub serves every window, since a viewer subscribes by session id alone.
    @ObservationIgnored public var presentationHub: PresentationHub?
    /// searchesMarkdown is whether this host's markdown pages search and list their headings, so a markdown page handed
    /// here takes and reports that state. One answer per app, set by the app whose renderer does both.
    public static var searchesMarkdown = false
    /// Where agents' questions wait for the phone list, one book per host like the hub; nil keeps them off the list.
    @ObservationIgnored public var heldQuestions: HeldQuestions?
    /// mayHoldQuestion says whether a pane's agent question may wait for the list: a phone that takes list questions
    /// is paired and nobody is at a Mac or attached to the pane. The host answers false when it cannot tell.
    @ObservationIgnored public var mayHoldQuestion: ((Session, UUID) -> Bool)?
    /// Where this host's waiting sessions alert the paired phones, one per host like the held book; nil sends nothing.
    @ObservationIgnored public var phonePush: PhonePush?
    @ObservationIgnored var companionsFlushDue = false
    /// The remote overlay jobs this Mac handed to presenters, shared with the server like the hub.
    @ObservationIgnored public var overlayJobs: OverlayJobs?
    /// Told when an attached session's row is shown or leaves, undo and restoration included.
    @ObservationIgnored public var onRemoteRowVisibility: ((Session, Bool) -> Void)?
    /// onRemoteRowPromoted is told when an attached session's companion row becomes top-level, by any path.
    @ObservationIgnored public var onRemoteRowPromoted: ((Session) -> Void)?
    /// onRemotePanesMoved is told a row whose panes a layout or a remote window's catalog just moved. It runs before a
    /// view redraws, while the view that had the keyboard is still its window's first responder.
    @ObservationIgnored public var onRemotePanesMoved: ((Session) -> Void)?
    /// onOriginFrame sends a frame to an attached session's origin; false when the origin does not take it.
    @ObservationIgnored public var onOriginFrame: ((UUID, PresentationFrame.Body) -> Bool)?
    /// onReviewRoom is told an attached session has room for a review it refused, which its host offers again only after a
    /// lead report.
    @ObservationIgnored public var onReviewRoom: ((UUID) -> Void)?
    /// onReplicaPageChanged is told the local id of a page shown for an origin whose reported state changed.
    @ObservationIgnored public var onReplicaPageChanged: ((UUID) -> Void)?
    @ObservationIgnored var remoteTextWaits: [RemoteTextWait: CheckedContinuation<RemoteTextOutcome, Never>] = [:]
    /// remoteTextDeadline is how long a text page action waits for the presenter's result.
    @ObservationIgnored public var remoteTextDeadline = PresentationPageResult.deadline
    @ObservationIgnored let paneFinalizer: (([UUID]) -> Void)?
    /// heldElsewhere reports what the library's other windows hold of this one's panes; nil outside a library.
    @ObservationIgnored var heldElsewhere: (() -> HeldElsewhere)?
    /// onAttachedRowLeft closes every window's panels attached through a row that left this one; nil outside a library.
    @ObservationIgnored var onAttachedRowLeft: ((UUID) -> Void)?
    /// onSplitPromoted is told the session whose split pane took the primary slot, by any path. It runs before a view
    /// can redraw: afterwards a promotion looks the same as the split's own end.
    @ObservationIgnored var onSplitPromoted: ((UUID) -> Void)?
    /// daemonProbe reports a pane's Live daemon from the kernel. The app sets it only for a Live launch, and the server
    /// from its process table; without it no completion is saved, and on the app a pane with no realized surface takes
    /// no mail and a hidden split dies with the primary.
    @ObservationIgnored let daemonProbe: ((UUID) -> DaemonProbe)?
    /// daemonGenerations holds the leader shell first seen for a Live pane taking mail with no realized surface.
    /// A different shell later means another daemon took the identity, so the earlier mail is dropped.
    @ObservationIgnored var daemonGenerations: [UUID: DaemonShell] = [:]

    /// Told the pane identities of every session or split leaving the visible model, hard or soft, which
    /// can happen before any view was built for them. The launch spawn pacer discards those keys, or an
    /// expected key nobody can claim holds its queue at the head forever.
    @ObservationIgnored let launchPaneDrop: (([UUID]) -> Void)?
    /// Coalesces the high-frequency selection/font saves: a click-storm or a font ramp writes once after the
    /// burst settles instead of hitting disk per event.
    @ObservationIgnored let saveDebouncer = Debouncer()

    /// The quiet window before a scheduled (selection/font) save writes to disk.
    static let saveDebounceInterval: TimeInterval = 0.3

    /// Idle timeout after which the window auto-jumps its selection to the oldest blocked session, nil when
    /// auto-follow is off (the default). Set by the Settings fan-out; read imperatively by `noteUserActivity`
    /// (arming the debouncer) and the control tree, so no view reacts.
    @ObservationIgnored var autoFollowTimeout: TimeInterval?

    /// Whether auto-follow suppresses the jump while the current session is `active` (opt-in, default false).
    @ObservationIgnored var autoFollowStayOnActive = false

    /// Whether `nextAttention`/`previousAttention` also stop on `active` sessions. Set by the Settings fan-out.
    @ObservationIgnored public var attentionIncludesActive = false

    /// Whether GUI attention navigation walks every open window (`WindowLibrary.attentionStep`). Observed,
    /// unlike `attentionIncludesActive`, because the Navigate menu's enablement reads it.
    public var attentionNavigationAcrossWindows = false

    /// The last user interaction with this window (a keystroke or a manual selection), nil until the first.
    /// Stamped unconditionally by `noteUserActivity`, so the idle metric is independent of the feature being
    /// on. Stamped at high frequency and read imperatively, so no view may react to it.
    @ObservationIgnored var lastActivityAt: Date?

    /// Coalesces user activity into one deferred `autoFollowFire`: each `noteUserActivity` reschedules, so it
    /// fires only after `autoFollowTimeout` of idle. `internal`, not private, for the tests' `flush()` seam.
    @ObservationIgnored let autoFollowDebouncer = Debouncer()

    /// Coalesces the auto-follow status observer's deferred re-arms into one re-arm (and re-registration) per
    /// runloop turn, mirroring `DockBadgeController.scheduleRefresh`: one agent-status flip can fire several
    /// live observation trackers at once. `internal` only for the `AppStore+AutoFollow` extension.
    @ObservationIgnored var autoFollowRearmScheduled = false

    /// Non-zero while a non-terminal editor or transient overlay owns first responder (the sidebar rename
    /// field, an open command palette): `autoFollowFire` no-ops while positive, so an armed idle jump can't
    /// yank the selection out of an in-progress rename or reshuffle a palette's action target. A COUNT, not a
    /// bool, so independent suppressors overlap safely — each brackets itself with `suppressAutoFollow`/
    /// `resumeAutoFollow`, and one lifting while another holds keeps the jump suppressed. The app owns the
    /// first-responder knowledge, the store only the count; `internal` for the `AppStore+AutoFollow` extension
    /// and mutated only through the two public methods, so the app target cannot desync it.
    @ObservationIgnored var autoFollowSuppressionCount = 0

    /// headless marks agterm-server's store: every pane is a detached zmx daemon with no surface, so pane
    /// structure keys on `Session.daemonBackedPanes` and session effects go to the presenting Mac. Only the
    /// server sets it; a store on the Mac keeps every surface rule.
    public let headless: Bool

    /// askRegistry indexes this store's session asks and keeps their results.
    public let askRegistry: AskRegistry

    public init(workspaces: [Workspace] = [], selectedSessionID: UUID? = nil,
                persistence: PersistenceStore = PersistenceStore(),
                recentClosedStore: RecentClosedStore? = nil,
                recentClosedDidChange: (() -> Void)? = nil,
                snapshotDidSave: (() -> Void)? = nil,
                controlEventSink: ((ControlEventDraft) -> Void)? = nil,
                paneFinalizer: (([UUID]) -> Void)?,
                launchPaneDrop: (([UUID]) -> Void)? = nil,
                daemonProbe: ((UUID) -> DaemonProbe)? = nil,
                headless: Bool = false,
                askRegistry: AskRegistry = .shared) {
        self.headless = headless
        self.askRegistry = askRegistry
        self.workspaces = workspaces
        self.selectedSessionID = selectedSessionID
        self.persistence = persistence
        self.recentClosedStore = recentClosedStore
        self.recentClosedDidChange = recentClosedDidChange
        self.snapshotDidSave = snapshotDidSave
        self.controlEventSink = controlEventSink
        self.paneFinalizer = paneFinalizer
        self.launchPaneDrop = launchPaneDrop
        self.daemonProbe = daemonProbe
        observePaneFocus()
    }

    /// The currently selected session, derived from `selectedSessionID`.
    public var activeSession: Session? {
        guard let selectedSessionID else { return nil }
        return session(withID: selectedSessionID)
    }

    /// The workspace that holds the target without owning the selection: a FOREGROUND create, or a
    /// `selectWorkspace` on an empty one, which has no session to select. Without it a new workspace is never
    /// current (discussion #325): selection does not move on create, so Rename Workspace edited the previous
    /// one and the next new session landed there too. Dropped by a selection CHANGE
    /// (`selectedSessionID`'s observer, so a same-value write keeps it), by `selectWorkspace` naming a
    /// workspace that HAS a session — which a same-value selection alone would not do — by removing the
    /// workspace, by the focus filter hiding it, and by `restore(from:)`. A BACKGROUND create (`revealNewWorkspace: false`)
    /// never sets it, so a script's create cannot steer the GUI's next add.
    var freshWorkspaceID: UUID?

    /// Drops the fresh-workspace preference when that workspace is the one going away, so an Undo or Reopen
    /// re-inserting the same id cannot revive it. Every removal path calls this; a reorder must not.
    func forgetFreshWorkspace(_ workspaceID: UUID) {
        if freshWorkspaceID == workspaceID { freshWorkspaceID = nil }
    }

    /// Makes `workspaceID` the current one and selects its first session a snooze does not hide. Both halves are
    /// needed: the first session may already BE the selection, and a same-value write leaves the target
    /// alone; an empty or all-snoozed workspace has nothing to select at all, and reporting success while targeting
    /// somewhere else is what made `workspace.select --target <empty>` a lie. Nil for an unknown id or the root,
    /// which is not a workspace. Backs `workspace.select` and `navigateWorkspace`.
    @discardableResult
    public func selectWorkspace(_ workspaceID: UUID, recordsHistory: Bool = true) -> WorkspaceStep? {
        guard let workspace = namedWorkspaceIndex(of: workspaceID).map({ workspaces[$0] }) else { return nil }
        let hidden = snoozeHiddenIDs()
        if let first = workspace.sessions.first(where: { !hidden.contains($0.id) }) {
            let indicator = selectSession(first.id, recordsHistory: recordsHistory)
            freshWorkspaceID = nil
            return WorkspaceStep(workspaceID: workspaceID, indicator: indicator)
        }
        // an empty workspace the filter hides would be a target with no row: reveal it, the same
        // auto-reveal `addWorkspace` performs, so what is current is always on screen. the target itself
        // is live state outside `snapshot()`, so only the widened set is worth a write.
        let marked = focusedWorkspaceIDs
        revealNewFocusMember(workspaceID)
        freshWorkspaceID = workspaceID
        if focusedWorkspaceIDs != marked { save() }
        return WorkspaceStep(workspaceID: workspaceID, indicator: nil)
    }

    /// Drops the target when the focus filter has hidden it, so turning the filter off later cannot make it
    /// current again — hiding it hands targeting back for good. Called from the one focus commit point.
    func forgetHiddenFreshWorkspace() {
        guard let freshWorkspaceID else { return }
        if !visibleWorkspaces.contains(where: { $0.id == freshWorkspaceID }) { self.freshWorkspaceID = nil }
    }

    /// The workspace a new session lands in: a freshly created one, else the one container the tree is focused on
    /// while the selection lies outside it, else the selected session's (the root included), else the last named
    /// one, else the root (nil when there are none). Drives the bottom bar's add actions, File ▸ New Session / Open
    /// Directory / Rename Workspace, and resolves `active` for control-channel workspace targets.
    public var currentWorkspaceID: UUID? {
        if let freshWorkspaceID, workspaces.contains(where: { $0.id == freshWorkspaceID }) { return freshWorkspaceID }
        let selected = selectedSessionID.flatMap { workspace(forSession: $0)?.id }
        if showsOrdinaryTree, let sole = soleFocusedWorkspaceID, sole != selected { return sole }
        return selected ?? namedWorkspaces.last?.id ?? rootWorkspace?.id
    }

    /// The auto-generated name for the next new workspace (`workspace 1`, `workspace 2`, …).
    public var defaultWorkspaceName: String {
        "workspace \(namedWorkspaces.count + 1)"
    }

    /// Creates a workspace, last unless `index` places it among the named ones.
    /// With `revealNewWorkspace` (the default) and the filter ON, the new
    /// workspace JOINS the marked set so it is immediately visible — the auto-reveal contract, like
    /// `addSession`; widening rather than clearing keeps the rest filtered. `false` leaves the filter
    /// untouched: a background `session.new --no-select` create must not widen the view. `collapsed: true`
    /// (backing `workspace.new --collapsed`) starts it collapsed against the runtime default of expanded, so
    /// it can be filled with `addSession(select: false)` unopened. `revealNewWorkspace` also decides
    /// targeting: true makes this workspace `currentWorkspaceID` for as long as `freshWorkspaceID` holds it,
    /// false leaves the target where it is. `ensureWorkspace(named:revealNewWorkspace:)` forwards both.
    @discardableResult
    public func addWorkspace(name: String, collapsed: Bool = false, revealNewWorkspace: Bool = true,
                             tint: SidebarTint? = nil, at index: Int? = nil) -> Workspace {
        // the name feeds {AGT_WORKSPACE_NAME}; see TerminalText.
        let workspace = Workspace(name: TerminalText.sanitized(name), isExpanded: !collapsed, tint: tint)
        workspaces.insert(workspace, at: max(0, min(index ?? namedEndIndex, namedEndIndex)))
        if revealNewWorkspace {
            revealNewFocusMember(workspace.id)
            freshWorkspaceID = workspace.id
        }
        scheduleTreeChanged()
        save()
        return workspace
    }

    /// The first workspace whose name exactly equals `name` (case-sensitive, trimmed); nil when none matches
    /// or `name` is blank. Backs `session.new --workspace-name` (addressing by sidebar label, not id).
    public func workspace(named name: String) -> Workspace? {
        // the needle sanitizes like the stored names, or a raw control-char lookup misses its own workspace.
        guard let needle = TerminalText.sanitized(name).trimmedOrNil else { return nil }
        return workspaces.first { $0.name == needle }
    }

    /// The workspace named `name`, created if none exists (idempotent); `revealNewWorkspace` (default true)
    /// is forwarded to `addWorkspace` on the create path. Nil only when blank. Backs `--workspace-name --create-workspace`.
    @discardableResult
    public func ensureWorkspace(named name: String, revealNewWorkspace: Bool = true) -> Workspace? {
        // sanitize before the blank check, so a control-char-only name reads as blank instead of appending
        // an unmatchable empty-named workspace on every call.
        guard let needle = TerminalText.sanitized(name).trimmedOrNil else { return nil }
        return workspace(named: needle) ?? addWorkspace(name: needle, revealNewWorkspace: revealNewWorkspace)
    }

    /// Creates a session in the given workspace and selects it when `select` (the default) and its parent, if any, is not
    /// snoozed; `select: false`
    /// appends it in the background, leaving selection/focus/recency untouched (`session.new --no-select`).
    /// `name` seeds `customName` (trimmed; blank = the auto basename, matching `renameSession`). `at` nil
    /// appends, else inserts at the clamped index (`0...count`), backing `--after`/`--before`. Nil if no
    /// workspace matches.
    @discardableResult
    public func addSession(toWorkspace workspaceID: UUID, cwd: String, command: String? = nil,
                           name: String? = nil, wait: Bool = false, at index: Int? = nil, select: Bool = true,
                           remoteHost: String? = nil, remoteSessionID: String? = nil, tint: SidebarTint? = nil,
                           parentID: UUID? = nil,
                           content: SessionContent = .terminal, recordsHistory: Bool = true) -> Session? {
        guard let wsIndex = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return nil }
        // both reach a custom command's expansion — cwd through initialCwd, name through customName — so
        // both are sanitized here. See TerminalText.
        // `remoteHost` arrives here rather than being assigned after, because this call saves.
        let session = Session(initialCwd: TerminalText.sanitized(cwd),
                              customName: name.map(TerminalText.sanitized)?.trimmedOrNil,
                              remoteHost: remoteHost, remoteSessionID: remoteSessionID, content: content)
        session.initialCommand = command
        session.commandWait = wait
        session.tint = tint
        session.parentID = parentID
        let select = select && !hasSnoozedParent(session)
        let parentIndex = parentID.flatMap { id in workspaces[wsIndex].sessions.firstIndex { $0.id == id } }
        if let index = index ?? parentIndex.map({ Self.groupEnd(from: $0, in: workspaces[wsIndex].sessions) }) {
            let destination = insertionIndex(for: session, near: index, in: workspaces[wsIndex].sessions)
            workspaces[wsIndex].sessions.insert(session, at: destination)
        } else {
            workspaces[wsIndex].sessions.append(session)
        }
        // ahead of the selection, so a consumer hears of the session before it hears it was selected
        emitSessionCreated(session, workspace: workspaceID)
        if select {
            if recordsHistory { navigationHistory.record(to: session.id, from: selectedSessionID) }
            selectedSessionID = session.id
            disableFocusIfSelectionOutsideSet(session.id) // a control-driven add into another workspace must reveal it
            recordRecency()
        }
        save()
        return session
    }

    /// Selects a session (nil clears) and persists. A non-nil id matching no session is ignored, leaving the
    /// current selection; nil always deselects. Backs the sidebar's `List(selection:)`, so a click persists
    /// (debounced) rather than waiting for the next structural mutation, and clears the visited session's
    /// unseen badge. An `autoReset` indicator (the one-time `completed` flash) must not persist once you leave
    /// it, so it resets to idle on the session moved to here, and `selectedSessionID`'s observer resets the one
    /// moved from; a non-`autoReset` one (active/blocked) is untouched. Returns the destination's pre-reset indicator to reveal its tagged pane,
    /// nil when that pane is another host's with no counterpart here.
    @discardableResult
    public func selectSession(_ sessionID: UUID?, sidebarSelection selectionIDs: [UUID]? = nil,
                              recordsHistory: Bool = true) -> AgentIndicator? {
        if let sessionID, session(withID: sessionID) == nil { return nil }
        // read before the reset below, which forgets that the pane is unknown
        let destination = sessionID.flatMap { session(withID: $0) }
        let destinationIndicator = destination?.remotePresentation?.statusOwnerUnknown == true ? nil : destination?.agentIndicator
        let previous = selectedSessionID
        if recordsHistory, let sessionID { navigationHistory.record(to: sessionID, from: previous) }
        selectedSessionID = sessionID
        if let selectionIDs {
            setSidebarSelection(selectionIDs)
        } else {
            replaceSidebarSelection(with: sessionID)
        }
        disableFocusIfSelectionOutsideSet(sessionID)
        if let sessionID { markSeen(sessionID) }
        clearAutoResetIndicator(sessionID)
        recordRecency()
        scheduleSave()
        return destinationIndicator
    }

    /// Reset a session's indicator to idle when marked `autoReset`; no-op for nil, unknown, or non-autoReset.
    private func clearAutoResetIndicator(_ id: UUID?) {
        guard let id, let session = session(withID: id), session.reportedIndicator.autoReset else { return }
        clearStatus(id, reason: .select)
    }

    /// Clears a session's unseen-notification badge; no-op for an unknown id, and never saves (ephemeral).
    public func clearUnseen(_ sessionID: UUID) {
        session(withID: sessionID)?.unseenCount = 0
    }

    /// Pushes the current selection to the front of the recency stack (the Ctrl-Tab order); no-op when none.
    func recordRecency() {
        if let selectedSessionID { sessionRecency.push(selectedSessionID) }
    }

    func removeFromRecency(_ id: UUID) {
        sessionRecency.remove(id)
    }

    /// Removes a session, tears down its surface, and — if it was active — reselects the most-recently-active
    /// surviving session in scope (`closeReselectionTarget(after:removing:)`), falling back to the positional neighbor;
    /// returns the Recent Closed entry written for it, if any.
    @discardableResult
    public func closeSession(_ sessionID: UUID, alreadyFinalized: UUID? = nil) -> UUID? {
        closeSessionGroup(sessionID, companions: companions(of: sessionID), alreadyFinalized: alreadyFinalized)
    }

    /// The check and hard close use the same group without yielding the store's actor.
    public func closeSessionChecked(_ sessionID: UUID, expectCompanions: Set<UUID>) -> Result<CheckedSessionClose, CheckedSessionClose.Refusal> {
        guard !isRemoteWindow else { return .failure(.remoteSession) }
        guard let session = session(withID: sessionID) else { return .failure(.missingSession) }
        let liveSessions = workspaces.lazy.flatMap(\.sessions)
        let companions = Array(liveSessions.filter { $0.parentID == sessionID })
        guard session.remoteHost == nil, companions.allSatisfy({ $0.remoteHost == nil }) else { return .failure(.remoteSession) }
        let companionIDs = companions.map(\.id)
        guard Set(companionIDs) == expectCompanions else { return .failure(.companionsChanged) }
        let closing = [sessionID] + companionIDs
        let closingIDs = Set(closing)
        let liveMatches = liveSessions.filter { closingIDs.contains($0.id) }
        guard liveMatches.count == closingIDs.count, pendingHeldSessionIDs().isDisjoint(with: closingIDs) else {
            return .failure(.ambiguousSession)
        }
        guard parkedCompanions(of: closingIDs).isEmpty else { return .failure(.parkedCompanions) }
        let recent = closeSessionGroup(sessionID, companions: companions, alreadyFinalized: nil)
        return .success(CheckedSessionClose(closed: closing, recent: recent))
    }

    private func closeSessionGroup(_ sessionID: UUID, companions: [Session], alreadyFinalized: UUID?) -> UUID? {
        // a parent closes with its companions; one Recent Closed entry carries the whole group
        // recorded before the companions close, which takes a page companion's page with it
        let recorded = companions.filter(\.isPersistable).map { sessionSnapshot($0) }
        for companion in companions.reversed() {
            _ = closeSession(companion.id, alreadyFinalized: alreadyFinalized, recordsRecent: false)
        }
        // a converted companion can still own a parked companion recorded under it
        defer { finalizeParkedCompanions(of: [sessionID] + companions.map(\.id)) }
        return closeSession(sessionID, alreadyFinalized: alreadyFinalized, recordsRecent: true, companions: recorded)
    }

    /// closeSessionRow closes one row and none of its companions: a catalog row's companions leave only when
    /// their own catalog sessions do.
    func closeSessionRow(_ sessionID: UUID, alreadyFinalized: UUID? = nil) {
        _ = closeSession(sessionID, alreadyFinalized: alreadyFinalized, recordsRecent: false)
    }

    func closeSession(_ sessionID: UUID, alreadyFinalized: UUID?, recordsRecent: Bool, recordsRemote: Bool = true, companions: [SessionSnapshot] = []) -> UUID? {
        guard let location = location(ofSession: sessionID) else { return nil }
        let wasActive = selectedSessionID == sessionID
        let workspace = workspaces[location.workspaceIndex]
        let removed = workspace.sessions[location.sessionIndex]
        releaseLeavingSession(removed)
        workspaces[location.workspaceIndex].sessions.remove(at: location.sessionIndex)
        emitSessionClosed(removed, workspace: workspace.id)
        dropLaunchPanes([removed])
        let recent = recordsRemote ? recordClosedSession(removed, workspace: workspace, at: location, local: recordsRecent, companions: companions) : nil
        finalizePaneIdentities([removed], alreadyFinalized: alreadyFinalized)
        removed.surface?.teardown()
        removed.splitSurface?.teardown()
        removed.teardownOverlaySlot()
        removed.teardownPaneOverlays()
        removed.scratchSurface?.teardown()
        removed.discardHudBody()
        removed.discardInfo()
        WatermarkStorage.removeAllRenderedText(sessionID: sessionID) // drop any rendered .text PNG; the session is gone
        sessionRecency.remove(sessionID)
        pruneHistory([sessionID])
        if wasActive {
            selectedSessionID = closeReselectionTarget(after: location, removing: sessionID)
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID) // the reselected session may live outside the marked set
            recordRecency()
        } else {
            pruneSidebarSelection()
            holdSnoozeHiddenSelection()
        }
        dropFromFlaggedOrder([sessionID])
        save()
        return recent
    }

    /// Whether a workspace may be removed: any named one, the last included, which leaves the root.
    public var canRemoveWorkspace: Bool { !namedWorkspaces.isEmpty }

    /// Removes a workspace and every session in it, tearing down their surfaces and pruning the recency
    /// stack. No-op for the root or an unknown id. If the active session lived
    /// there, `workspaceRemovalTarget(at:)` reselects the most recent still VISIBLE session, falling back to
    /// the positional walk only when nothing is visible, nil when none remain.
    public func removeWorkspace(_ workspaceID: UUID) {
        guard let index = namedWorkspaceIndex(of: workspaceID) else { return }
        let workspace = workspaces[index]
        let removingActive = selectedSessionID.map { id in workspace.sessions.contains { $0.id == id } } ?? false
        // record the membership BEFORE `dropFocusMember` below prunes it, so Reopen Closed Item can re-mark it
        recordRecentClosedWorkspace(workspace, selectedSessionID: removingActive ? selectedSessionID : nil,
                                    focusMember: focusedWorkspaceIDs.contains(workspaceID), workspaceIndex: index)
        for session in workspace.sessions {
            releaseLeavingSession(session)
            emitSessionClosed(session, workspace: workspace.id)
        }
        if workspace.sessions.isEmpty { scheduleTreeChanged() }
        finalizePaneIdentities(workspace.sessions)
        dropLaunchPanes(workspace.sessions)
        for session in workspace.sessions {
            session.surface?.teardown()
            session.splitSurface?.teardown()
            session.teardownOverlaySlot()
            session.teardownPaneOverlays()
            session.scratchSurface?.teardown()
            session.discardHudBody()
            session.discardInfo()
            WatermarkStorage.removeAllRenderedText(sessionID: session.id) // drop any rendered .text PNG; the session is gone
            sessionRecency.remove(session.id)
        }
        pruneHistory(workspace.sessions.map(\.id))
        dropFocusMember(workspaceID) // a marked root is gone; the filter goes with the last member
        workspaces.remove(at: index)
        forgetFreshWorkspace(workspaceID)
        finalizeParkedCompanions(of: workspace.sessions.map(\.id))
        if removingActive {
            selectedSessionID = workspaceRemovalTarget(at: index)
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID) // the reselected session may live outside the marked set
            recordRecency()
        } else {
            pruneSidebarSelection()
        }
        dropFromFlaggedOrder(workspace.sessions.map(\.id))
        save()
    }

    /// Moves a workspace to `index` among its siblings, mirroring `moveSession`'s remove/clamp/insert/save
    /// shape; `index` is the destination position **after** the move's removal (clamped). No-op on unknown.
    public func moveWorkspace(_ id: UUID, at index: Int) {
        guard let current = namedWorkspaceIndex(of: id) else { return }
        let before = workspaces.map(\.id)
        let workspace = workspaces.remove(at: current)
        let dest = max(0, min(index, namedEndIndex))
        workspaces.insert(workspace, at: dest)
        if before != workspaces.map(\.id) { scheduleTreeChanged() }
        save()
    }

    /// Reorders a workspace one step among its siblings (`up`/`down`/`top`/`bottom`) via `moveWorkspace`.
    /// No-op (no write) on an unknown id or when the move would leave order unchanged (already at that end).
    public func reorderWorkspace(_ id: UUID, _ direction: ReorderDirection) {
        guard let current = namedWorkspaceIndex(of: id) else { return }
        guard let dest = direction.destinationIndex(from: current, count: namedWorkspaces.count) else { return }
        moveWorkspace(id, at: dest)
    }

    /// The owning workspace id, the session's index in it, and that workspace's session count; nil for an
    /// unknown id. One tree walk for the sidebar drag handler, feeding the host-free `SidebarDrop` resolver.
    public func sessionLocation(ofSession id: UUID) -> (workspace: UUID, index: Int, count: Int)? {
        guard let loc = location(ofSession: id) else { return nil }
        let workspace = workspaces[loc.workspaceIndex]
        return (workspace.id, loc.sessionIndex, workspace.sessions.count)
    }

    /// Steps the selection through the flattened VISIBLE/FILTERED session list in the sidebar's visual order
    /// (`navigableSessions`: the flagged set in `.flagged` mode, the MARKED workspaces' sessions while the
    /// focus filter is applied, else all). `next`/`previous` move one and WRAP WITHIN that set, never leaking
    /// across the filter; `first`/`last` jump to its ends; with no/invalid selection `next`/`previous` land
    /// on the first session; `position` selects that place or no-ops past the end (`navigationError`
    /// says why); `back`/`forward` step through `navigationHistory`. No-op on an empty list.
    /// Routes through `selectSession`, inheriting recency,
    /// badge clearing, persistence and workspace derivation. Targets are always in-set, so nav never triggers
    /// `disableFocusIfSelectionOutsideSet` — that stays the safety net for an explicit cross-set select.
    @discardableResult
    public func navigateSession(_ direction: SessionNavigation, recordsHistory: Bool = true) -> AgentIndicator? {
        let sessions = navigableSessions
        let ids = sessions.map(\.id)
        guard let first = ids.first, let last = ids.last else { return nil }
        let target: UUID
        switch direction {
        case .first: target = first
        case .last: target = last
        case .next, .previous:
            if let current = selectedSessionID, let i = ids.firstIndex(of: current) {
                let step = direction == .next ? 1 : -1
                target = ids[((i + step) % ids.count + ids.count) % ids.count] // cycle within the filtered set
            } else {
                target = first
            }
        case .nextVisible, .previousVisible:
            let folded = foldedSessionIDs()
            guard let found = sessionTarget(in: sessions, forward: direction == .nextVisible, startAtFirst: true, matching: { !folded.contains($0.id) }) else { return nil }
            target = found
        case .nextAttention, .previousAttention:
            guard let found = sessionTarget(in: sessions, forward: direction == .nextAttention, matching: stopsAttentionNavigation) else { return nil }
            target = found
        case .position(let position):
            guard ids.indices.contains(position - 1) else { return nil }
            target = ids[position - 1]
        case .back, .forward:
            return navigateHistory(forward: direction == .forward)
        }
        return selectSession(target, recordsHistory: recordsHistory)
    }

    /// The error for a `position` past the end of `navigableSessions`, or for a history step with no
    /// reachable target; nil for any other direction.
    public func navigationError(_ direction: SessionNavigation) -> String? {
        switch direction {
        case .back, .forward:
            guard !canNavigateHistory(direction) else { return nil }
            return "no session to go \(direction == .back ? "back" : "forward") to"
        default:
            break
        }
        guard case .position(let position) = direction else { return nil }
        let count = navigableSessions.count
        guard position > count else { return nil }
        return "no session at position \(position): \(count) navigable"
    }

    /// Steps the CURRENT workspace one place through the named `visibleWorkspaces`, WRAPPING, via
    /// `selectWorkspace`, so a focus filter confines it as it does session nav; the root is never a step.
    /// Collapse state is deliberately NOT a term: skipping a folded workspace would let the sidebar's fold
    /// silently rewrite where a keystroke lands. Nil with nowhere to step, which `canStepWorkspaces`
    /// decides. Backs `next_workspace`/`previous_workspace` and `workspace.go`.
    @discardableResult
    public func navigateWorkspace(_ direction: WorkspaceNavigation, recordsHistory: Bool = true) -> WorkspaceStep? {
        guard canStepWorkspaces else { return nil }
        let ids = visibleWorkspaces.filter { !$0.isRoot }.map(\.id)
        let target: UUID
        if let current = currentWorkspaceID, let i = ids.firstIndex(of: current) {
            let step = direction == .next ? 1 : -1
            target = ids[((i + step) % ids.count + ids.count) % ids.count]
        } else {
            // current sits outside the visible set: land on the end the step comes from, so the first
            // keystroke enters the set rather than no-opping, mirroring `navigateSession`'s fallback.
            target = direction == .next ? ids[0] : ids[ids.count - 1]
        }
        return selectWorkspace(target, recordsHistory: recordsHistory)
    }

    /// Scan from the current position even when the selection itself is folded. Wrap once,
    /// excluding the current session so a step with no other match leaves it alone.
    private func sessionTarget(in sessions: [Session], forward: Bool, startAtFirst: Bool = false, matching accepts: (Session) -> Bool) -> UUID? {
        let count = sessions.count
        let step = forward ? 1 : -1
        let curIndex = sessions.firstIndex { $0.id == selectedSessionID }
        if startAtFirst, curIndex == nil { return sessions.first(where: accepts)?.id }
        let start = curIndex ?? (forward ? -1 : count)
        for k in 1...count {
            let idx = ((start + step * k) % count + count) % count
            if let curIndex, idx == curIndex { break } // wrapped back to the current session, none other
            if accepts(sessions[idx]) { return sessions[idx].id }
        }
        return nil
    }

    /// Records a session's terminal font size (points) and persists it, debounced so a held ⌘+/⌘− ramp
    /// coalesces into one write. No-ops when unchanged, so a DPI-change cell-size event doesn't write.
    public func setFontSize(_ sessionID: UUID, _ size: Double) {
        guard let session = session(withID: sessionID), session.fontSize != size else { return }
        session.fontSize = size
        scheduleSave()
    }

    /// Clears every per-session font-size override (no write when none was set). Called on an appearance
    /// change: the shared ghostty `update_config` resets live surfaces to the default, so the pins must match.
    public func resetSessionFontSizes() {
        var changed = false
        for workspace in workspaces {
            for session in workspace.sessions where session.fontSize != nil {
                session.fontSize = nil
                changed = true
            }
        }
        if changed { save() }
    }

    /// Sets this window's sidebar visibility and persists it. Clean no-op (no write) when unchanged, so menu,
    /// toolbar, palette and control callers need not duplicate the persistence gate.
    public func setSidebarVisible(_ visible: Bool) {
        guard sidebarVisible != visible else { return }
        sidebarVisible = visible
        save()
        // refresh ControlServer's window.list cache: a GUI-only toggle is no control command, so the cached
        // sidebarVisible would lag until the next one.
        NotificationCenter.default.post(name: .agtermSidebarVisibilityChanged, object: nil)
    }

    /// Flips this window's sidebar visibility and persists the new state.
    public func toggleSidebarVisible() {
        setSidebarVisible(!sidebarVisible)
    }

    /// setSidebarMode sets the mode and persists it, leaving any projection; clean no-op when unchanged, so delta-computed
    /// control/menu callers stay idempotent. BOTH flips reselect when they would hide the active session.
    public func setSidebarMode(_ mode: SidebarMode) {
        guard sidebarMode != mode || activeProjection != nil else { return }
        let leavesProjection = activeProjection != nil
        sidebarMode = mode
        activeProjection = nil
        pruneSidebarSelection()
        reselectIfSelectionHidden()
        save()
        if leavesProjection { scheduleTreeChanged() }
    }

    /// Sets one workspace's expand/collapse state and persists it; clean no-op for an unknown id or when
    /// unchanged. The sidebar calls this for a GENUINE per-row user toggle only (a row click or the
    /// disclosure triangle), never a programmatic reveal, so a deliberate collapse survives a later reveal of
    /// a session inside it and never touches another workspace's state (unlike `setWorkspacesExpanded`).
    public func setWorkspaceExpanded(_ id: UUID, expanded: Bool) {
        guard let index = namedWorkspaceIndex(of: id), workspaces[index].isExpanded != expanded else { return }
        workspaces[index].isExpanded = expanded
        save()
    }

    /// The workspace rows the sidebar renders OPEN, mirrored from its outline. View state: not persisted, not
    /// in `snapshot()`, and deliberately at odds with `Workspace.isExpanded` wherever a reveal opened a row
    /// collapsed on disk. `@ObservationIgnored` — the mirror is written from inside the outline's own update
    /// pass, where an observed write would feed back into the rebuild that caused it.
    @ObservationIgnored public private(set) var sidebarExpandedWorkspaceIDs = Set<UUID>()

    /// Records what the outline now shows expanded. Called by the sidebar coordinator alone.
    public func noteSidebarExpansion(_ ids: Set<UUID>) {
        sidebarExpandedWorkspaceIDs = ids
    }

    @ObservationIgnored private(set) var sidebarExpandedParentIDs = Set<UUID>()

    /// Records every parent the outline shows open, reveals included. A host that shows a sidebar must call this and
    /// `noteSidebarExpansion`, or visible steps skip every companion.
    public func noteSidebarParentExpansion(_ ids: Set<UUID>) {
        sidebarExpandedParentIDs = ids
    }

    /// Follow the outline while shown. When hidden, use saved folds and the ordinary tree's sole-focus reveal.
    /// Flagged layouts never nest companions, even in the flagged tree.
    private func foldedSessionIDs() -> Set<UUID> {
        guard rendersWorkspaceRows(flaggedLayout: flaggedLayout) else { return [] }
        let focused = showsOrdinaryTree ? soleFocusedWorkspaceID : nil
        var folded = Set<UUID>()
        for workspace in workspaces {
            let open = sidebarVisible ? sidebarExpandedWorkspaceIDs.contains(workspace.id)
                : workspace.isExpanded || workspace.id == focused
            if !workspace.isRoot && !open {
                folded.formUnion(workspace.sessions.map(\.id))
            } else if sidebarMode == .tree {
                let expanded = sidebarVisible ? sidebarExpandedParentIDs : Set(workspace.sessions.filter(\.isExpanded).map(\.id))
                for session in workspace.sessions {
                    if let parent = session.parentID, !expanded.contains(parent) { folded.insert(session.id) }
                }
            }
        }
        return folded
    }

    /// Whether the CURRENT workspace is folded ON SCREEN — what Collapse/Expand Workspace acts on, NOT the
    /// persisted `!isExpanded` the `collapsed` read-back reports. The two diverge constantly here, since a
    /// reveal opens the owner of a newly selected session without persisting and this workspace is by
    /// definition the selection's owner: the persisted flag would call a visibly open row collapsed and spend
    /// the keystroke re-persisting. With no sidebar there are no rows to read.
    public var isCurrentWorkspaceCollapsed: Bool {
        guard let id = currentWorkspaceID else { return false }
        guard sidebarVisible else { return workspaces.first(where: { $0.id == id })?.isExpanded == false }
        return !sidebarExpandedWorkspaceIDs.contains(id)
    }

    /// Marks each workspace expanded iff its id is in `expandedIDs`, one `save()` for the whole diff and no
    /// write when nothing changed. Backs Expand / Collapse Workspaces, which set every workspace at once;
    /// per-row toggles use `setWorkspaceExpanded` instead.
    public func setWorkspacesExpanded(_ expandedIDs: Set<UUID>) {
        var changed = false
        for index in workspaces.indices where !workspaces[index].isRoot {
            let expanded = expandedIDs.contains(workspaces[index].id)
            if workspaces[index].isExpanded != expanded {
                workspaces[index].isExpanded = expanded
                changed = true
            }
        }
        if changed { save() }
    }

    func log(_ message: @autoclosure () -> String) {
        NSLog("agterm: %@", message())
    }

    // MARK: - Derivation

    /// The workspace that owns the given session, if any.
    public func workspace(forSession sessionID: UUID) -> Workspace? {
        guard let location = location(ofSession: sessionID) else { return nil }
        return workspaces[location.workspaceIndex]
    }

    /// The session with the given id across all workspaces, if any.
    public func session(withID sessionID: UUID) -> Session? {
        for workspace in workspaces {
            if let session = workspace.sessions.first(where: { $0.id == sessionID }) { return session }
        }
        return nil
    }

    func location(ofSession sessionID: UUID) -> (workspaceIndex: Int, sessionIndex: Int)? {
        for (wi, workspace) in workspaces.enumerated() {
            if let si = workspace.sessions.firstIndex(where: { $0.id == sessionID }) { return (wi, si) }
        }
        return nil
    }

    func orderedSessionIDs(matching ids: Set<UUID>) -> [UUID] {
        displayWorkspaces.flatMap(\.sessions).map(\.id).filter { ids.contains($0) }
    }

    /// Picks the next selection after removing the session at `location`: the session that shifted into the
    /// removed slot, else the previous one in that workspace, else the first session of any remaining one.
    func reselectionTarget(after location: (workspaceIndex: Int, sessionIndex: Int)) -> UUID? {
        let sessions = workspaces[location.workspaceIndex].sessions
        if location.sessionIndex < sessions.count { return sessions[location.sessionIndex].id }
        if location.sessionIndex > 0, !sessions.isEmpty {
            return sessions[min(location.sessionIndex - 1, sessions.count - 1)].id
        }
        for workspace in displayWorkspaces {
            if let first = workspace.sessions.first { return first.id }
        }
        return nil
    }

}
