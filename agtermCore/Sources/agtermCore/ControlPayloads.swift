import Foundation

// Nested `ControlResult` payloads, kept out of `ControlProtocol.swift` so that file stays inside the
// 1000-line limit.

/// The restore-mode policy, read by `restore.mode` and repeated as `zmx list`'s header.
///
/// Modes travel as raw strings even though the producer holds a typed `RestoreMode`. `RestoreMode`'s own
/// decoder is deliberately lossy — an unknown raw value becomes `.none` so a settings file written by a
/// newer build is not discarded — and reusing it here would make a stale CLI print a future mode as
/// `none`, the mode that reaps every daemon. Every other evolvable enum on a control node is projected
/// the same way.
public struct ControlRestoreStatus: Codable, Sendable, Equatable {
    /// What settings.json holds, and so what the NEXT launch will request.
    public let configured: String
    /// What THIS process requested at launch. Differs from `configured` once Settings changes mid-run.
    public let requestedAtLaunch: String
    /// What the launch actually got: `none` when live was requested but ineligible.
    public let active: String
    public let restartRequired: Bool
    /// Why live fell back, present ONLY when live was actually requested and refused. The launch decision
    /// carries a probed reason even under `none`/`rerun`, and reporting that would tell a rerun user their
    /// shell is unsupported for a mode they never asked for.
    public let unavailableReason: String?

    public init(configured: RestoreMode, requestedAtLaunch: RestoreMode, active: RestoreMode,
                unavailableReason: String?) {
        self.configured = configured.rawValue
        self.requestedAtLaunch = requestedAtLaunch.rawValue
        self.active = active.rawValue
        restartRequired = configured != requestedAtLaunch
        self.unavailableReason = requestedAtLaunch == .live && active != .live ? unavailableReason : nil
    }
}

/// ControlUpdateStatus is the app's update schedule; `lastCheck` is epoch seconds, omitted before any check.
public struct ControlUpdateStatus: Codable, Sendable, Equatable {
    public let automaticChecks: Bool
    public let lastCheck: Double?

    public init(automaticChecks: Bool, lastCheck: Double?) {
        self.automaticChecks = automaticChecks
        self.lastCheck = lastCheck
    }
}

/// The refusal a `ControlActions` conformer gives for a command this platform does not implement, so the
/// default implementations and any host wording it the same way cannot drift.
public enum ControlActionsUnsupported {
    public static func message(_ command: String) -> String {
        "\(command) is not supported on this platform"
    }
}

public struct CheckedSessionClose: Sendable {
    public enum Refusal: Error {
        case missingSession, ambiguousSession
        case windowNotFound(UUID), windowNotOpen
        case remoteSession, companionsChanged, parkedCompanions, unsupported
    }

    public let closed: [UUID]
    public let recent: UUID?

    public init(closed: [UUID], recent: UUID?) {
        self.closed = closed
        self.recent = recent
    }
}

/// One row of `zmx list`: a daemon, a pane that claims one, or both.
///
/// State and observation travel as raw strings for the same reason the restore modes do — a strict enum
/// on the wire would make a future state fail the WHOLE response rather than one field.
public struct ControlZmxEntry: Codable, Sendable, Equatable {
    public let daemon: String
    public let state: String
    public let observation: String
    /// Present only when the daemon was observed running; absent for an unreadable or missing one.
    public let clients: Int?
    public let leaderPID: Int32?
    public let windowID: String?
    /// Absent for an unindexed window, whose name lives only in the `windows.json` entry it is missing from.
    public let windowName: String?
    public let windowState: String?
    public let workspaceID: String?
    public let workspaceName: String?
    public let sessionID: String?
    public let sessionName: String?
    public let pane: String?
    /// outdated is true when the daemon was created before the launch's recorded zmx build change; omitted otherwise.
    public let outdated: Bool?

    public init(row: ZmxInventoryRow, outdatedBefore: Date? = nil) {
        daemon = row.daemon
        state = row.state.rawValue
        observation = row.observation.rawValue
        clients = row.clients
        leaderPID = row.leaderPID
        windowID = row.claim?.windowID.uuidString
        windowName = row.claim?.windowName
        windowState = row.claim?.windowState.rawValue
        workspaceID = row.claim?.workspaceID?.uuidString
        workspaceName = row.claim?.workspaceName
        sessionID = row.claim?.sessionID.uuidString
        sessionName = row.claim?.sessionName
        pane = row.claim?.pane.rawValue
        outdated = LiveReset.isOutdated(created: row.createdAt, cutoff: outdatedBefore) ? true : nil
    }
}

/// What a caller on another machine needs to reach these daemons over ssh. Neither is guessable from the
/// far side, so a remote attach cannot be built without asking.
public struct ControlZmxEndpoint: Codable, Sendable, Equatable {
    /// Absolute path to the zmx this instance invokes: inside the app bundle, or a debug override.
    public let executable: String
    /// The `ZMX_DIR` its daemons live under, hashed from this instance's state directory.
    public let socketDirectory: String

    public init(executable: String, socketDirectory: String) {
        self.executable = executable
        self.socketDirectory = socketDirectory
    }
}

/// One pane of a remote session and the daemon behind it.
public struct ControlRemotePane: Codable, Sendable, Equatable {
    /// `left` or `right`, matching the local pane vocabulary.
    public let pane: String
    public let daemon: String
    /// Argv of what the far side reports running in this pane, so a caller can say what it is about to
    /// attach to. Omitted when the remote reports none, which a plain idle shell does.
    public let foreground: [String]?

    public init(pane: String, daemon: String, foreground: [String]? = nil) {
        self.pane = pane
        self.daemon = daemon
        self.foreground = foreground
    }
}

/// A session on another machine, with every pane resolved to a live daemon. A session whose panes did not
/// all resolve is absent rather than partial — see `RemoteTreeMerger`.
public struct ControlRemoteSession: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    /// Where this session lives on the far side: show the names, group by the ids. Neither rename path
    /// nor `addWorkspace` enforces uniqueness, so grouping by name merges two windows called `main`, and
    /// the window id alone still merges two `dev` workspaces inside one of them.
    public let windowID: String
    public let windowName: String
    public let workspaceID: String
    public let workspaceName: String
    /// workspaceRoot is true for a session among the far side's top-level sessions, omitted otherwise and from an
    /// older origin.
    public let workspaceRoot: Bool?
    /// The far side's own note of what the session is FOR, when its owner set one.
    public let context: String?
    public let cwd: String
    /// Divider direction, present only for a session that has a split.
    public let splitAxis: String?
    public let panes: [ControlRemotePane]
    /// status is omitted for idle sessions and older origins.
    public let status: String?
    public let statusColor: String?
    public let statusShape: String?
    /// parent is the far side's parent session of a companion, omitted for a top-level session.
    public let parent: String?
    /// content is `page` for a page, which has no panes; a page companion attaches only under its parent's row.
    public let content: String?
    /// companions lists every companion of a top-level session in sidebar order, attachable or not, so a
    /// group attach can keep that order and name a member it could not bring. `[]` means none; nil means
    /// unknown, which is what a companion row and an older origin carry.
    public let companions: [ControlRemoteMember]?
    /// scratch is the session's Live scratch daemon, pane `scratch`; omitted when none runs or the origin predates it.
    public let scratch: ControlRemotePane?

    public init(id: String, name: String, windowID: String, windowName: String, workspaceID: String,
                workspaceName: String, context: String? = nil, cwd: String, splitAxis: String?,
                panes: [ControlRemotePane], status: String? = nil, statusColor: String? = nil,
                statusShape: String? = nil, parent: String? = nil, content: String? = nil,
                companions: [ControlRemoteMember]? = nil, scratch: ControlRemotePane? = nil,
                workspaceRoot: Bool? = nil) {
        self.workspaceRoot = workspaceRoot
        self.scratch = scratch
        self.parent = parent
        self.content = content
        self.companions = companions
        self.id = id
        self.name = name
        self.windowID = windowID
        self.windowName = windowName
        self.workspaceID = workspaceID
        self.workspaceName = workspaceName
        self.context = context
        self.cwd = cwd
        self.splitAxis = splitAxis
        self.panes = panes
        self.status = status
        self.statusColor = statusColor
        self.statusShape = statusShape
    }

    /// placeLabel names where the session lives on the far side: `window/workspace`, the window alone for a
    /// top-level session.
    public var placeLabel: String { workspaceRoot == true ? windowName : "\(windowName)/\(workspaceName)" }
}

/// ControlRemoteGroup is `zmx.attach.group`'s receipt. `membershipKnown` is false when the origin did not list
/// its groups, so a companion it did not list cannot be named as missing.
public struct ControlRemoteGroup: Codable, Sendable, Equatable {
    public let membershipKnown: Bool
    public let companions: [ControlRemoteGroupMember]

    public init(membershipKnown: Bool, companions: [ControlRemoteGroupMember]) {
        self.membershipKnown = membershipKnown
        self.companions = companions
    }
}

/// ControlRemoteGroupMember is one companion's outcome: `id` is the local row it created, which may have closed
/// since, and `error` why it was not attached.
public struct ControlRemoteGroupMember: Codable, Sendable, Equatable {
    public let origin: String
    public let id: String?
    public let error: String?

    public init(origin: String, id: String? = nil, error: String? = nil) {
        self.origin = origin
        self.id = id
        self.error = error
    }
}

public struct ControlRemoteMember: Codable, Sendable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// `zmx tree [HOST]`'s payload: every open window's attachable sessions, and the one endpoint they all
/// attach through.
public struct ControlRemoteTree: Codable, Sendable, Equatable {
    /// The ssh destination the REQUESTING app was given, stamped on by it after decoding; never the far
    /// side's own idea of its hostname. Absent from the bare local projection, which nothing sshed to.
    public let host: String?
    public let endpoint: ControlZmxEndpoint
    public let sessions: [ControlRemoteSession]
    /// The presentation protocol version this app speaks. Absent from an app that predates the presentation
    /// stream, which is how an attaching Mac learns not to open one.
    public let presentation: Int?
    /// headless is true from agterm-server, which has no screen of its own to show what its presenter refuses;
    /// absent from a Mac.
    public let headless: Bool?

    public init(host: String?, endpoint: ControlZmxEndpoint, sessions: [ControlRemoteSession],
                presentation: Int? = nil, headless: Bool? = nil) {
        self.host = host
        self.endpoint = endpoint
        self.sessions = sessions
        self.presentation = presentation
        self.headless = headless
    }

    /// This answer with the ssh destination the requesting app was given. A field added to this type has to
    /// be copied here too, or the requesting app loses it.
    public func stamped(host: String) -> ControlRemoteTree {
        ControlRemoteTree(host: host, endpoint: endpoint, sessions: sessions, presentation: presentation, headless: headless)
    }
}

/// `zmx list`'s payload. Carries the restore status as a header so a reader can tell whether the rows
/// describe a live-mode instance without a second call, and `inventoryComplete` because a false one is
/// what makes every unmatched row `unknown` rather than an orphan.
public struct ControlZmxInventory: Codable, Sendable, Equatable {
    public let restore: ControlRestoreStatus
    public let inventoryComplete: Bool
    /// Header rather than per row: one instance has one zmx and one socket directory. Optional so a
    /// remote reader can tell an older server apart from one that reports nothing to attach to.
    public let endpoint: ControlZmxEndpoint?
    /// The Live sessions reset state, repeated from the tree top level; omitted when nothing is pending
    /// and no launch has consumed a marker.
    public let liveReset: ControlLiveResetReadback?
    public let entries: [ControlZmxEntry]

    public init(restore: ControlRestoreStatus, result: ZmxInventoryResult, endpoint: ControlZmxEndpoint? = nil,
                liveReset: ControlLiveResetReadback? = nil, outdatedBefore: Date? = nil) {
        self.restore = restore
        inventoryComplete = result.inventoryComplete
        self.endpoint = endpoint
        self.liveReset = liveReset
        entries = result.rows.map { ControlZmxEntry(row: $0, outdatedBefore: outdatedBefore) }
    }
}

/// `zmx.reset`'s acknowledgement: what was confirmed for the next launch. `pending` is true once the
/// app holds the set and is about to quit.
public struct ControlLiveResetStatus: Codable, Sendable, Equatable {
    public let sessions: Int
    public let panes: Int
    public let pending: Bool
    /// outdated is how many of `sessions` predate the recorded zmx build change; omitted when none.
    public let outdated: Int?
    /// staleHost is how many of `sessions` run under a session host of an earlier helper build or login;
    /// omitted when none.
    public let staleHost: Int?

    public init(sessions: Int, panes: Int, pending: Bool, outdated: Int? = nil, staleHost: Int? = nil) {
        self.sessions = sessions
        self.panes = panes
        self.pending = pending
        self.outdated = outdated
        self.staleHost = staleHost
    }
}

/// The reset's read-back on the tree top level and the `zmx list` header. `pending` is the confirmed pane
/// count held in memory until the quit; `last` is the outcome of the launch that consumed a marker.
public struct ControlLiveResetReadback: Codable, Sendable, Equatable {
    public let pending: Int?
    public let last: LiveReset.Outcome?

    public init(pending: Int?, last: LiveReset.Outcome?) {
        self.pending = pending
        self.last = last
    }
}

/// `surface.cursor`'s payload, nested so a `row` could join it additively rather than by a rename.
///
/// There is no row: `tl_px_y` is the text BASELINE against an IME point at the cell bottom, leaving a term
/// no probe separates from the row, and `adjust-font-baseline = 30` was measured reporting row 5 for a caret
/// on row 4. `GhosttySurfaceView.readCursorColumn` owns why the horizontal twin is exact.
///
/// A column is a signal, not an assertion about content: past the prompt it proves the line is not empty,
/// AT the prompt it proves nothing, the caret having possibly moved back over text.
public struct ControlCursor: Codable, Sendable, Equatable {
    /// Zero-based, counted from the left edge of the grid.
    public let column: Int

    public init(column: Int) {
        self.column = column
    }
}

/// ControlPageDocument is what `session.overlay.page` read from an HTML overlay in one step, so `page` always names
/// the document read. `page` is the address `tree` reports for the page; exactly one of `html` and `text` is set.
public struct ControlPageDocument: Codable, Sendable, Equatable {
    /// maxBytes bounds the UTF-8 body, the limit document and text pages read with.
    public static let maxBytes = 4 << 20

    public let page: String
    public let title: String?
    public let html: String?
    public let text: String?

    public init(page: String, title: String?, html: String?, text: String?) {
        self.page = page
        self.title = title
        self.html = html
        self.text = text
    }
}

/// ControlRemoteList is `remote.list`'s answer: the `remotes.conf` entries in file order.
public struct ControlRemoteList: Codable, Sendable, Equatable {
    public let entries: [ControlRemoteEntry]

    public init(entries: [ControlRemoteEntry]) {
        self.entries = entries
    }
}

/// ControlRemoteEntry is one `remotes.conf` entry; `isSelf` is encoded as `self`, present only when true.
public struct ControlRemoteEntry: Codable, Sendable, Equatable {
    public let destination: String
    public let label: String
    public let isSelf: Bool?

    enum CodingKeys: String, CodingKey {
        case destination, label
        case isSelf = "self"
    }

    public init(destination: String, label: String, isSelf: Bool) {
        self.destination = destination
        self.label = label
        self.isSelf = isSelf ? true : nil
    }
}
