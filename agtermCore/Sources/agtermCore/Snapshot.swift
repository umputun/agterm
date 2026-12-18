import Foundation

/// The persisted form of the whole app state: a plain value tree mirroring the `@MainActor` model with no
/// live `Session`/`Workspace` references. `Equatable` for round-trip tests, `Sendable` because it is built
/// on `@MainActor` and handed to the file writer as a value.
///
/// Every field after `workspaces` is Optional for forward-compat: a snapshot written before the field
/// existed decodes with the default each doc names, instead of failing the load and wiping the saved tree.
/// Same for the `WorkspaceSnapshot`/`SessionSnapshot` fields below.
public struct Snapshot: Codable, Equatable, Sendable {
    /// Bumped when the on-disk shape changes; a mismatch makes the loader start fresh.
    public static let currentVersion = 1

    public var version: Int
    public var selectedSessionID: UUID?
    public var workspaces: [WorkspaceSnapshot]
    /// The window's sidebar width in points; nil = the default.
    public var sidebarWidth: Double?
    /// Whether the window's sidebar is shown; nil = the default (shown).
    public var sidebarVisible: Bool?
    /// Which view the sidebar renders (the workspace tree or the flagged view); nil = `.tree`.
    public var sidebarMode: SidebarMode?
    /// The workspaces marked in the sidebar focus set, in tree order; nil = nothing marked.
    public var focusedWorkspaceIDs: [UUID]?
    /// Whether the focus filter applies to the marked set; nil = off. Persisted apart so it keeps members.
    public var focusEnabled: Bool?
    /// Most-recently-selected session ids, front = current, so the Ctrl-Tab switcher's order survives a
    /// relaunch. Restore drops ids no longer in the tree; nil = selection only.
    public var sessionRecency: [UUID]?
    /// flaggedOrder is the flagged working set's saved order (`AppStore.flaggedOrder`); nil restores in tree
    /// order.
    public var flaggedOrder: [UUID]?
    /// catalogOperations is the operation table of the catalog this store serves, saved with it; nil before its first operation.
    public var catalogOperations: CatalogOperationTable?
    /// sidebarPanel is the window's sidebar panel; nil when it has none.
    public var sidebarPanel: SidebarPanelSnapshot?

    public init(version: Int = Snapshot.currentVersion, selectedSessionID: UUID? = nil,
                workspaces: [WorkspaceSnapshot] = [], sidebarWidth: Double? = nil, sidebarVisible: Bool? = nil,
                sidebarMode: SidebarMode? = nil, focusedWorkspaceIDs: [UUID]? = nil, focusEnabled: Bool? = nil,
                sessionRecency: [UUID]? = nil, flaggedOrder: [UUID]? = nil) {
        self.version = version
        self.selectedSessionID = selectedSessionID
        self.workspaces = workspaces
        self.sidebarWidth = sidebarWidth
        self.sidebarVisible = sidebarVisible
        self.sidebarMode = sidebarMode
        self.focusedWorkspaceIDs = focusedWorkspaceIDs
        self.focusEnabled = focusEnabled
        self.sessionRecency = sessionRecency
        self.flaggedOrder = flaggedOrder
    }

    enum CodingKeys: String, CodingKey {
        case version, selectedSessionID, workspaces, sidebarWidth, sidebarVisible, sidebarMode
        case focusedWorkspaceIDs, focusEnabled, sessionRecency, flaggedOrder, catalogOperations, sidebarPanel
    }

    /// The legacy single-workspace focus key from before the focus SET existed. Its own key type with no
    /// stored property, so re-encoding a migrated snapshot drops it instead of writing the legacy key back
    /// on every load-mutate-save path, and no extra `CodingKeys` case blocks the synthesized `encode(to:)`.
    private enum LegacyCodingKeys: String, CodingKey {
        case focusedWorkspaceID
    }

    /// Custom decode so EVERY optional is LOSSY: a present-but-invalid value (a malformed UUID, an unknown
    /// enum raw value from a newer build, a wrong JSON type from a hand edit) drops to nil. `Optional`
    /// alone tolerates only a MISSING key, so one bad value would fail the whole `Snapshot` and
    /// `PersistenceStore.load` would start fresh, wiping every workspace and session over a non-essential
    /// field. `WorkspaceSnapshot` and `SessionSnapshot` below guard their own optionals the same way, so
    /// the whole tree survives a bad optional at any depth.
    ///
    /// What still throws is identity and payload: `version`, `workspaces`, and each nested `id`/`name`/
    /// `cwd`/`sessions`. That gap is real and unclosed, not a safe floor: a hand-edited `"cwd": 5` on one
    /// session still wipes the entire tree, the same #360 path these guards exist to close. It stands
    /// because the alternatives each cost something this one does not, never because throwing is cheaper.
    /// It is the most destructive outcome available. Recovering the field keeps a session pointing
    /// somewhere the user never left it; dropping the element loses that session silently. Pick one
    /// deliberately before treating this line as settled.
    ///
    /// A parse-level failure is outside all of it: unterminated JSON never reaches these guards, and
    /// `save` writes atomically so the app itself cannot leave that behind.
    ///
    /// Also migrates the legacy `focusedWorkspaceID`: its presence implied the filter was on, so it becomes
    /// a one-member ENABLED set. Neither key present decodes to nil/nil — an empty, disabled filter.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        selectedSessionID = (try? c.decodeIfPresent(UUID.self, forKey: .selectedSessionID)) ?? nil
        workspaces = try c.decode([WorkspaceSnapshot].self, forKey: .workspaces)
        sidebarWidth = (try? c.decodeIfPresent(Double.self, forKey: .sidebarWidth)) ?? nil
        sidebarVisible = (try? c.decodeIfPresent(Bool.self, forKey: .sidebarVisible)) ?? nil
        sidebarMode = (try? c.decodeIfPresent(SidebarMode.self, forKey: .sidebarMode)) ?? nil
        sidebarPanel = (try? c.decodeIfPresent(SidebarPanelSnapshot.self, forKey: .sidebarPanel)) ?? nil
        let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyFocus = (try? legacyContainer.decodeIfPresent(UUID.self, forKey: .focusedWorkspaceID)) ?? nil
        // `Result` separates a FAILED decode from an absent key. `try?` cannot: SE-0230 flattens it, so
        // both arrive as nil. The migration below must fire only on absence, because on a malformed set it
        // would take the legacy id and force `focusEnabled` true over an explicit `false` in the same file.
        let decodedIDs = Result { try c.decodeIfPresent([UUID].self, forKey: .focusedWorkspaceIDs) }
        let ids = (try? decodedIDs.get()) ?? nil
        if case .success(.none) = decodedIDs, let legacyID = legacyFocus {
            focusedWorkspaceIDs = [legacyID]
            focusEnabled = true
        } else {
            focusedWorkspaceIDs = ids
            focusEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .focusEnabled)) ?? nil
        }
        sessionRecency = (try? c.decodeIfPresent([UUID].self, forKey: .sessionRecency)) ?? nil
        flaggedOrder = (try? c.decodeIfPresent([UUID].self, forKey: .flaggedOrder)) ?? nil
        catalogOperations = (try? c.decodeIfPresent(CatalogOperationTable.self, forKey: .catalogOperations)) ?? nil
    }
}

/// One persisted workspace: its identity, name, and ordered sessions.
public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var sessions: [SessionSnapshot]
    /// The INVERSE of `isExpanded`, so missing → expanded (the default) and only a collapsed workspace
    /// writes it — an all-expanded tree serializes byte-identically to a legacy snapshot.
    public var collapsed: Bool?
    /// The workspace row's tint; nil = none, and absent from the file so an untinted tree stays unchanged.
    public var tint: SidebarTint?
    /// attached holds the workspace's rows attached from another host; nil when it has none.
    public var attached: [AttachedSessionSnapshot]?
    /// true only for the window's root container; absent for every named workspace, so a tree without top-level
    /// sessions differs from a legacy snapshot by the root entry alone.
    public var root: Bool?

    public init(id: UUID, name: String, sessions: [SessionSnapshot], collapsed: Bool? = nil,
                tint: SidebarTint? = nil, attached: [AttachedSessionSnapshot]? = nil, root: Bool? = nil) {
        self.id = id
        self.name = name
        self.sessions = sessions
        self.collapsed = collapsed
        self.tint = tint
        self.attached = attached
        self.root = root
    }

    enum CodingKeys: String, CodingKey {
        case id, name, sessions, collapsed, tint, attached, root
    }

    /// Custom decode so `collapsed` is LOSSY, matching the other two snapshot types: the synthesized
    /// decode would throw on a hand-edited `"collapsed": "yes"`, failing the whole workspace and making
    /// `PersistenceStore.load` wipe the tree over one row's expansion arrow.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        sessions = try c.decode([SessionSnapshot].self, forKey: .sessions)
        collapsed = (try? c.decodeIfPresent(Bool.self, forKey: .collapsed)) ?? nil
        tint = (try? c.decodeIfPresent(SidebarTint.self, forKey: .tint)) ?? nil
        attached = (try? c.decodeIfPresent([AttachedSessionSnapshot].self, forKey: .attached)) ?? nil
        root = (try? c.decodeIfPresent(Bool.self, forKey: .root)) ?? nil
    }
}

/// One persisted session: its identity, optional custom name, and the working directory to re-spawn a
/// fresh shell in. `cwd` is the live `currentCwd`, or the `initialCwd` before any PWD report.
public struct SessionSnapshot: Codable, Equatable, Sendable {
    public var id: UUID
    public var paneIdentity: UUID?
    public var splitPaneIdentity: UUID?
    public var customName: String?
    public var cwd: String
    /// Whether the session was shown as a split; nil = not split. On restore the split pane
    /// re-spawns a fresh shell, like the primary.
    public var isSplit: Bool?
    /// Whether a split exists even when hidden; nil follows the legacy `isSplit` value.
    public var hasSplit: Bool?
    /// The shown split's divider direction; nil/missing restores the legacy left/right arrangement.
    public var splitAxis: SplitAxis?
    /// The terminal font size in points; nil = the ghostty config default.
    public var fontSize: Double?
    /// The split (right) pane's working directory, so each pane restores to its OWN cwd. The live
    /// `splitCwd`, or its restore seed before the split reports a PWD; nil when there is no split.
    public var splitCwd: String?
    /// The split divider's primary-pane fraction of the pane area below the titlebar band. Within
    /// `AppStore.splitRatioMin...splitRatioMax` (~0.05...0.95) — capture skips degenerate extremes, restore
    /// clamps; nil restores the even default.
    public var splitRatio: Double?
    /// Whether the session is in the flagged working-set; nil = not flagged.
    public var flagged: Bool?
    /// What the session is FOR (`session.context`), shown in the title bar; nil = none set. Survives a
    /// relaunch by design — it states durable purpose, so nothing expires it but an explicit clear.
    public var context: String?
    /// The sidebar row's tint (`session.tint`); nil = none.
    public var tint: SidebarTint?
    /// The main pane's last captured foreground command (full argv), which the next launch runs again in `rerun`
    /// mode, or in `live` when the pane's daemon is gone.
    public var foregroundCommand: [String]?
    /// The split (right) pane's foreground command (full argv), the split analogue of `foregroundCommand`.
    public var splitForegroundCommand: [String]?
    /// The command the session was created with (`session.new --command`); the quit-time capture cannot see
    /// it — the pane's foreground process GROUP is led by setuid-root `login`, whose argv is unreadable, and
    /// the capture deliberately does not descend — hence persisted separately so a command session re-runs
    /// it on restore instead of coming back a plain shell. A live `foregroundCommand` wins.
    public var initialCommand: String?
    /// Whether a `--command` session holds its surface after the command exits (`--wait`), so a restored
    /// command session holds again instead of vanishing. nil (missing key) decodes as false.
    public var commandWait: Bool?
    /// The split pane's creation command, the split analogue of `initialCommand`.
    public var splitInitialCommand: String?
    /// Whether the split pane's creation command holds after exit. nil (missing key) decodes as false.
    public var splitCommandWait: Bool?
    /// The session's background watermark (image or rasterized text); nil = none. `.text` re-renders its PNG.
    public var backgroundWatermark: BackgroundWatermark?
    /// paneBackgrounds holds the left/right overrides of `backgroundWatermark`; the scratch's is never persisted.
    public var paneBackgrounds: PaneBackgrounds?
    /// The main pane's restore-command override (`session.restore`), winning over `foregroundCommand` and
    /// `initialCommand` on the next launch. Tri-state: nil = no override, `""` = a plain shell, a command =
    /// that shell line. Sticky — unlike `foregroundCommand` it is not consumed, so it stays set until changed.
    public var restoreCommand: String?
    /// The split (right) pane's restore-command override, the split analogue of `restoreCommand`.
    public var splitRestoreCommand: String?
    /// `Session.lastSelectedAt` as epoch seconds; nil when no selection timestamp has been recorded.
    public var lastSelectedAt: Double?
    /// parentID is the parent's id for a companion.
    public var parentID: UUID?
    /// collapsed is written only when true, so an unfolded tree matches a legacy snapshot.
    public var collapsed: Bool?
    /// page is a page row's page; nil is a terminal, so a snapshot written before page rows restores unchanged.
    public var page: PageSnapshot?
    /// ended is written only when true; see `Session.ended`.
    public var ended: Bool?
    /// scratchPaneIdentity names the zmx daemon behind a Live scratch, so a relaunch adopts it hidden.
    public var scratchPaneIdentity: UUID?
    /// leads are the attach nonces each Live pane's next attach reclaims from, by pane identity
    /// (`ZmxLeadBook.savedLead`); a pane that followed has none.
    public var leads: [UUID: String]?
    /// snoozedUntil is the session's own snooze return time in epoch seconds; nil = not snoozed.
    public var snoozedUntil: Double?
    /// snoozeMode is the raw `SnoozeWakeMode` of that snooze; an unknown value restores as quiet.
    public var snoozeMode: String?
    /// snoozeParentReported, snoozeParentUntil and snoozeParentMode are what an attached session's origin reported it
    /// inherits from its parent there: reported with no return time is an explicit none.
    public var snoozeParentReported: Bool?
    public var snoozeParentUntil: Double?
    public var snoozeParentMode: String?

    public init(id: UUID, paneIdentity: UUID? = nil, splitPaneIdentity: UUID? = nil,
                customName: String?, cwd: String, isSplit: Bool? = nil, hasSplit: Bool? = nil,
                splitAxis: SplitAxis? = nil, fontSize: Double? = nil,
                splitCwd: String? = nil, splitRatio: Double? = nil, flagged: Bool? = nil,
                foregroundCommand: [String]? = nil, splitForegroundCommand: [String]? = nil,
                initialCommand: String? = nil, commandWait: Bool? = nil,
                splitInitialCommand: String? = nil, splitCommandWait: Bool? = nil,
                backgroundWatermark: BackgroundWatermark? = nil, paneBackgrounds: PaneBackgrounds? = nil,
                restoreCommand: String? = nil, splitRestoreCommand: String? = nil,
                context: String? = nil, lastSelectedAt: Double? = nil, tint: SidebarTint? = nil,
                parentID: UUID? = nil, collapsed: Bool? = nil, page: PageSnapshot? = nil, ended: Bool? = nil,
                scratchPaneIdentity: UUID? = nil, leads: [UUID: String]? = nil,
                snoozedUntil: Double? = nil, snoozeMode: String? = nil, snoozeParentUntil: Double? = nil,
                snoozeParentMode: String? = nil, snoozeParentReported: Bool? = nil) {
        self.id = id
        self.snoozeParentReported = snoozeParentReported
        self.snoozeParentUntil = snoozeParentUntil
        self.snoozeParentMode = snoozeParentMode
        self.snoozedUntil = snoozedUntil
        self.snoozeMode = snoozeMode
        self.leads = leads
        self.scratchPaneIdentity = scratchPaneIdentity
        self.page = page
        self.ended = ended
        self.parentID = parentID
        self.collapsed = collapsed
        self.paneIdentity = paneIdentity
        self.splitPaneIdentity = splitPaneIdentity
        self.customName = customName
        self.cwd = cwd
        self.isSplit = isSplit
        self.hasSplit = hasSplit
        self.splitAxis = splitAxis
        self.fontSize = fontSize
        self.splitCwd = splitCwd
        self.splitRatio = splitRatio
        self.flagged = flagged
        self.foregroundCommand = foregroundCommand
        self.splitForegroundCommand = splitForegroundCommand
        self.initialCommand = initialCommand
        self.commandWait = commandWait
        self.splitInitialCommand = splitInitialCommand
        self.splitCommandWait = splitCommandWait
        self.backgroundWatermark = backgroundWatermark
        self.paneBackgrounds = paneBackgrounds
        self.restoreCommand = restoreCommand
        self.splitRestoreCommand = splitRestoreCommand
        self.context = context
        self.lastSelectedAt = lastSelectedAt
        self.tint = tint
    }

    mutating func dropCapturedCommands() {
        foregroundCommand = nil
        splitForegroundCommand = nil
    }

    enum CodingKeys: String, CodingKey {
        case id, paneIdentity, splitPaneIdentity, customName, cwd, isSplit, hasSplit, splitAxis
        case fontSize, splitCwd, splitRatio, flagged
        case foregroundCommand, splitForegroundCommand, initialCommand, commandWait
        case splitInitialCommand, splitCommandWait, backgroundWatermark, paneBackgrounds
        case restoreCommand, splitRestoreCommand, context, lastSelectedAt, tint, parentID, collapsed, page, ended
        case scratchPaneIdentity, leads, snoozedUntil, snoozeMode, snoozeParentUntil, snoozeParentMode, snoozeParentReported
    }

    /// Custom decode so every optional is LOSSY, matching `Snapshot.init(from:)`: an unknown
    /// `kind`/`fit`/`position` after a DOWNGRADE, or any hand-edit typo, drops that field to nil rather
    /// than throwing. A throw here fails the whole `SessionSnapshot`, which fails the `workspaces` array
    /// above it, and `PersistenceStore.load` starts fresh, wiping everything over one session's font size.
    /// `id` and `cwd` stay strict, and that is the unclosed half: a session that cannot say which it is
    /// or where to spawn is not restorable, but throwing here costs the WHOLE tree, not this one session.
    /// See `Snapshot.init(from:)` above for the trade-off and why it has not been picked yet.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        paneIdentity = (try? c.decodeIfPresent(UUID.self, forKey: .paneIdentity)) ?? nil
        splitPaneIdentity = (try? c.decodeIfPresent(UUID.self, forKey: .splitPaneIdentity)) ?? nil
        customName = (try? c.decodeIfPresent(String.self, forKey: .customName)) ?? nil
        cwd = try c.decode(String.self, forKey: .cwd)
        isSplit = (try? c.decodeIfPresent(Bool.self, forKey: .isSplit)) ?? nil
        hasSplit = (try? c.decodeIfPresent(Bool.self, forKey: .hasSplit)) ?? nil
        splitAxis = (try? c.decodeIfPresent(SplitAxis.self, forKey: .splitAxis)) ?? nil
        fontSize = (try? c.decodeIfPresent(Double.self, forKey: .fontSize)) ?? nil
        splitCwd = (try? c.decodeIfPresent(String.self, forKey: .splitCwd)) ?? nil
        splitRatio = (try? c.decodeIfPresent(Double.self, forKey: .splitRatio)) ?? nil
        flagged = (try? c.decodeIfPresent(Bool.self, forKey: .flagged)) ?? nil
        foregroundCommand = (try? c.decodeIfPresent([String].self, forKey: .foregroundCommand)) ?? nil
        splitForegroundCommand = (try? c.decodeIfPresent([String].self, forKey: .splitForegroundCommand)) ?? nil
        initialCommand = (try? c.decodeIfPresent(String.self, forKey: .initialCommand)) ?? nil
        commandWait = (try? c.decodeIfPresent(Bool.self, forKey: .commandWait)) ?? nil
        splitInitialCommand = (try? c.decodeIfPresent(String.self, forKey: .splitInitialCommand)) ?? nil
        splitCommandWait = (try? c.decodeIfPresent(Bool.self, forKey: .splitCommandWait)) ?? nil
        backgroundWatermark = (try? c.decodeIfPresent(BackgroundWatermark.self, forKey: .backgroundWatermark)) ?? nil
        paneBackgrounds = (try? c.decodeIfPresent(PaneBackgrounds.self, forKey: .paneBackgrounds)) ?? nil
        restoreCommand = (try? c.decodeIfPresent(String.self, forKey: .restoreCommand)) ?? nil
        splitRestoreCommand = (try? c.decodeIfPresent(String.self, forKey: .splitRestoreCommand)) ?? nil
        lastSelectedAt = (try? c.decodeIfPresent(Double.self, forKey: .lastSelectedAt)) ?? nil
        tint = (try? c.decodeIfPresent(SidebarTint.self, forKey: .tint)) ?? nil
        parentID = (try? c.decodeIfPresent(UUID.self, forKey: .parentID)) ?? nil
        collapsed = (try? c.decodeIfPresent(Bool.self, forKey: .collapsed)) ?? nil
        // a present descriptor this build cannot use keeps the row a page, so it never spawns a shell or a daemon
        do {
            page = try c.decodeIfPresent(PageSnapshot.self, forKey: .page)
        } catch {
            page = PageSnapshot(source: .unreadable(PageSnapshot.unreadableReason))
        }
        ended = (try? c.decodeIfPresent(Bool.self, forKey: .ended)) ?? nil
        scratchPaneIdentity = (try? c.decodeIfPresent(UUID.self, forKey: .scratchPaneIdentity)) ?? nil
        leads = (try? c.decodeIfPresent([UUID: String].self, forKey: .leads)) ?? nil
        snoozedUntil = (try? c.decodeIfPresent(Double.self, forKey: .snoozedUntil)) ?? nil
        snoozeMode = (try? c.decodeIfPresent(String.self, forKey: .snoozeMode)) ?? nil
        snoozeParentUntil = (try? c.decodeIfPresent(Double.self, forKey: .snoozeParentUntil)) ?? nil
        snoozeParentMode = (try? c.decodeIfPresent(String.self, forKey: .snoozeParentMode)) ?? nil
        snoozeParentReported = (try? c.decodeIfPresent(Bool.self, forKey: .snoozeParentReported)) ?? nil
        // the only field checked for CONTENT, not just type: a hand-edited context carrying a newline or
        // 300 bytes would otherwise reach the title bar and the JSON read-back intact.
        let storedContext = (try? c.decodeIfPresent(String.self, forKey: .context)) ?? nil
        if let storedContext, case let .valid(value) = Session.validateContext(storedContext) {
            context = value
        } else {
            context = nil
        }
    }
}

/// PageSnapshot is a page row's saved page: the file, URL or markdown file it shows and the options it was opened
/// with, or the unreadable marker of a saved one this build could not use.
public struct PageSnapshot: Codable, Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case file(path: String, grantRoot: String?)
        case url(URL)
        case markdown(path: String)
        case unreadable(String)
    }

    /// unreadableReason is what a page row shows when its saved descriptor could not be read.
    public static let unreadableReason = "the saved page names no file or http(s) URL this version can open"

    public var source: Source
    public var javascript: Bool
    public var acceptFiles: Bool
    public var navigation: Bool
    public var chromeless: Bool
    public var persistent: Bool
    public var browse: Bool
    /// backgroundColor is the `#rrggbb` painted behind the page; nil is the theme's.
    public var backgroundColor: String?

    public init(source: Source, javascript: Bool = false, acceptFiles: Bool = false, navigation: Bool = false,
                chromeless: Bool = false, persistent: Bool = false, browse: Bool = false, backgroundColor: String? = nil) {
        self.source = source
        self.javascript = javascript
        self.acceptFiles = acceptFiles
        self.navigation = navigation
        self.chromeless = chromeless
        self.persistent = persistent
        self.browse = browse
        self.backgroundColor = backgroundColor
    }

    /// init describes `overlay`'s page; nil for a source a page row cannot hold.
    public init?(overlay: HtmlOverlay, backgroundColor: String?) {
        switch overlay.source {
        case .file(let path, let grantRoot): source = .file(path: path, grantRoot: grantRoot)
        case .url(let url): source = .url(url)
        case .markdown(let path): source = .markdown(path: path)
        case .unreadable(let reason): source = .unreadable(reason)
        case .replica, .image, .text, .document, .pdf: return nil
        }
        javascript = overlay.javascript
        acceptFiles = overlay.acceptFiles
        navigation = overlay.navigation
        chromeless = overlay.chromeless
        persistent = overlay.persistent
        browse = overlay.browse
        self.backgroundColor = backgroundColor
    }

    /// makeOverlay builds the page under a fresh page id; an unreadable one starts failed with its reason.
    public func makeOverlay() -> HtmlOverlay {
        let html: HtmlSource
        var links: MarkdownLinkGrant?
        switch source {
        case .file(let path, let grantRoot): html = .file(path: path, grantRoot: grantRoot)
        case .url(let url): html = .url(url)
        case .markdown(let path):
            html = .markdown(path: path)
            // reopening a saved path follows its current symlink target
            links = navigation ? MarkdownPage.linkGrant(for: path) : nil
        case .unreadable(let reason): html = .unreadable(reason: reason)
        }
        var overlay = HtmlOverlay(source: html, navigation: navigation, javascript: javascript, acceptFiles: acceptFiles,
                                  chromeless: chromeless, persistent: persistent, browse: browse, markdownLinks: links)
        if case .unreadable(let reason) = source {
            overlay.loadState = .failed
            overlay.loadError = reason
        }
        return overlay
    }

    enum CodingKeys: String, CodingKey {
        case file, grantRoot, url, markdown, unreadable, javascript, acceptFiles, navigation, chromeless, persistent, browse, backgroundColor
    }

    // the source is strict and throws on a descriptor naming neither a file nor a web URL, which
    // `SessionSnapshot` keeps as the unreadable marker; the options are lossy like every other snapshot optional
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let reason = try c.decodeIfPresent(String.self, forKey: .unreadable) {
            source = .unreadable(reason)
        } else if let path = try c.decodeIfPresent(String.self, forKey: .file) {
            source = .file(path: path, grantRoot: (try? c.decodeIfPresent(String.self, forKey: .grantRoot)) ?? nil)
        } else if let path = try c.decodeIfPresent(String.self, forKey: .markdown) {
            source = .markdown(path: path)
        } else if let url = HtmlSource.webURL(try c.decode(String.self, forKey: .url)) {
            source = .url(url)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "not an http or https url")
        }
        let flag = { (key: CodingKeys) in ((try? c.decodeIfPresent(Bool.self, forKey: key)) ?? nil) ?? false }
        javascript = flag(.javascript)
        acceptFiles = flag(.acceptFiles)
        navigation = flag(.navigation)
        chromeless = flag(.chromeless)
        persistent = flag(.persistent)
        browse = flag(.browse)
        backgroundColor = (try? c.decodeIfPresent(String.self, forKey: .backgroundColor)) ?? nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch source {
        case .file(let path, let grantRoot):
            try c.encode(path, forKey: .file)
            try c.encodeIfPresent(grantRoot, forKey: .grantRoot)
        case .url(let url):
            try c.encode(url.absoluteString, forKey: .url)
        case .markdown(let path):
            try c.encode(path, forKey: .markdown)
        case .unreadable(let reason):
            try c.encode(reason, forKey: .unreadable)
        }
        let flags: [(CodingKeys, Bool)] = [(.javascript, javascript), (.acceptFiles, acceptFiles), (.navigation, navigation),
                                           (.chromeless, chromeless), (.persistent, persistent), (.browse, browse)]
        for (key, value) in flags where value { try c.encode(true, forKey: key) }
        try c.encodeIfPresent(backgroundColor, forKey: .backgroundColor)
    }
}
