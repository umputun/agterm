import Foundation

/// CatalogVersions is what an origin serving a catalog advertises: its build, the presentation protocol it speaks and
/// the catalog protocol. A Mac advertises it as `macCatalog` on `version`, never as `versions`.
public struct CatalogVersions: Codable, Equatable, Sendable {
    public var server: String
    public var protocolVersion: Int
    public var catalog: Int
    /// live is whether a Mac runs Live sessions, which its windows need to be served; agterm-server leaves it out.
    public var live: Bool?
    /// statusSince is set by an origin whose activity catalog says when each status took its value; nil predates it.
    public var statusSince: Bool?
    /// windows is set by a Mac that serves every window's catalog on one stream; nil predates it.
    public var windows: Bool?
    /// checkedClose is set by an origin serving `session.close.checked` for its catalog; nil predates it.
    public var checkedClose: Bool?

    public init(server: String, protocolVersion: Int, catalog: Int, live: Bool? = nil, statusSince: Bool? = nil,
                windows: Bool? = nil, checkedClose: Bool? = nil) {
        self.server = server
        self.protocolVersion = protocolVersion
        self.catalog = catalog
        self.live = live
        self.statusSince = statusSince
        self.windows = windows
        self.checkedClose = checkedClose
    }

    enum CodingKeys: String, CodingKey {
        case server, protocolVersion = "protocol", catalog, live, statusSince, windows, checkedClose
    }
}

/// CatalogWindowEntry is one window a Mac serves on its all-windows stream, listed in the Mac's window order.
public struct CatalogWindowEntry: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// CatalogLifecycle is `ended` for a session whose panes are all gone without their shell exiting; it stays in
/// the catalog until closed.
public enum CatalogLifecycle: String, Codable, Sendable {
    case live, ended
}

/// CatalogPane is one daemon-backed pane: its stable identity, the zmx daemon carrying it and how to reach it.
public struct CatalogPane: Codable, Equatable, Sendable {
    public var identity: UUID
    public var daemon: String
    public var endpoint: ControlZmxEndpoint
    /// pendingMessages is the pane's unacked mail on the server, omitted at none and by a server predating it.
    public var pendingMessages: Int?
    /// held marks a Mac origin's pane whose daemon is not running, listed so the row keeps its pane roles; the viewer
    /// shows it ended and never attaches it. agterm-server never sets it.
    public var held: Bool?

    public init(identity: UUID, daemon: String, endpoint: ControlZmxEndpoint, pendingMessages: Int? = nil, held: Bool? = nil) {
        self.identity = identity
        self.daemon = daemon
        self.endpoint = endpoint
        self.pendingMessages = pendingMessages
        self.held = held
    }
}

/// CatalogSessionFields is a session without its panes, which travel as their own changes.
public struct CatalogSessionFields: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var parent: UUID?
    public var cwd: String
    /// primary is the left pane's identity.
    public var primary: UUID
    /// axis is present only for a session that has a split.
    public var axis: String?
    /// shown is whether the split is shown.
    public var shown: Bool
    public var lifecycle: CatalogLifecycle
    /// scratch is the session's server scratch while its daemon runs, an ended session's included.
    public var scratch: CatalogScratch?
    /// page marks a page row, which has no pane; its `primary` is its own id.
    public var page: CatalogPage?
    /// customName is the session's manual name, empty when it has none, while `name` is its resolved label. A
    /// server predating it omits it, and its `name` then stands in as the manual name.
    public var customName: String?
    /// flagged and tint are the server's: `false` and `""` for none, nil only from a server predating them, whose
    /// viewer keeps its own. `tintOn` lists the parts a tint colors.
    public var flagged: Bool?
    public var tint: String?
    public var tintOn: [String]?
    /// context and status are sent only to a viewer whose hello asked for activity; nil is also none.
    public var context: String?
    public var status: CatalogStatus?
    /// statusSince is when the status took its value, idle included, in epoch seconds, sent with activity; nil is
    /// unchanged since the origin started.
    public var statusSince: Double?
    /// info is the session's own info line, sent with activity; nil is none. Its expiry is the origin's and arrives
    /// as nil.
    public var info: PresentationInfo?
    /// question is the agent question held for the phone list, sent with activity; nil is none.
    public var question: CatalogQuestion?
    /// snooze is the host's snooze of the session, a cleared value when it has none; nil only from a host predating it.
    public var snooze: SnoozeWire?

    public init(id: UUID, name: String, parent: UUID?, cwd: String, primary: UUID, axis: String?, shown: Bool,
                lifecycle: CatalogLifecycle, scratch: CatalogScratch? = nil, page: CatalogPage? = nil,
                customName: String? = nil, flagged: Bool? = nil, tint: String? = nil, tintOn: [String]? = nil,
                context: String? = nil, status: CatalogStatus? = nil, statusSince: Double? = nil,
                info: PresentationInfo? = nil, question: CatalogQuestion? = nil, snooze: SnoozeWire? = nil) {
        self.id = id
        self.snooze = snooze
        self.name = name
        self.parent = parent
        self.cwd = cwd
        self.primary = primary
        self.axis = axis
        self.shown = shown
        self.lifecycle = lifecycle
        self.scratch = scratch
        self.page = page
        self.customName = customName
        self.flagged = flagged
        self.tint = tint
        self.tintOn = tintOn
        self.context = context
        self.status = status
        self.statusSince = statusSince
        self.info = info
        self.question = question
    }
}

/// CatalogStatus is a session's agent status, absent while idle: its state, the pane that set it, and the glyph the
/// origin draws for it. color and shape are resolved there, nil meaning the built-in default.
public struct CatalogStatus: Codable, Equatable, Sendable {
    public var state: AgentStatus
    public var pane: PresentationPane
    public var color: String?
    /// shape is a `StatusShape` raw name, kept a string so a shape added later reaches an older phone as unknown
    /// instead of failing the frame.
    public var shape: String?
    /// blink is true or absent.
    public var blink: Bool?

    public init(state: AgentStatus, pane: PresentationPane, color: String? = nil, shape: String? = nil, blink: Bool? = nil) {
        self.state = state
        self.pane = pane
        self.color = color
        self.shape = shape
        self.blink = blink
    }
}

/// CatalogPage is a page row's page: `file` or `url`, its identity text, and the server's zmx endpoint, which
/// names the server for the row's binding as a pane's endpoint does.
public struct CatalogPage: Codable, Equatable, Sendable {
    public var kind: String
    public var identity: String
    public var endpoint: ControlZmxEndpoint

    public init(kind: String, identity: String, endpoint: ControlZmxEndpoint) {
        self.kind = kind
        self.identity = identity
        self.endpoint = endpoint
    }
}

/// CatalogScratch is a session's scratch on agterm-server: its daemon, attached like a pane, and whether it is shown.
public struct CatalogScratch: Codable, Equatable, Sendable {
    public var pane: CatalogPane
    public var shown: Bool

    public init(pane: CatalogPane, shown: Bool) {
        self.pane = pane
        self.shown = shown
    }
}

/// CatalogSession is a session with its panes, the primary pane first.
public struct CatalogSession: Codable, Equatable, Sendable {
    public var fields: CatalogSessionFields
    public var panes: [CatalogPane]

    public init(fields: CatalogSessionFields, panes: [CatalogPane]) {
        self.fields = fields
        self.panes = panes
        normalize()
    }

    public var id: UUID { fields.id }

    /// normalize puts the primary pane first, the one pane order the wire knows.
    mutating func normalize() {
        guard let index = panes.firstIndex(where: { $0.identity == fields.primary }), index > 0 else { return }
        panes.insert(panes.remove(at: index), at: 0)
    }

    public init(from decoder: Decoder) throws {
        fields = try CatalogSessionFields(from: decoder)
        panes = try decoder.container(keyedBy: CodingKeys.self).decode([CatalogPane].self, forKey: .panes)
        normalize()
    }

    public func encode(to encoder: Encoder) throws {
        try fields.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(panes, forKey: .panes)
    }

    enum CodingKeys: String, CodingKey {
        case panes
    }
}

public struct CatalogWorkspace: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// tint is the server's, as on a session: `""` for none, nil only from a server predating it.
    public var tint: String?
    public var tintOn: [String]?
    /// root marks the origin's root container, the one a viewer adopts as its own; nil for a named workspace and from
    /// an origin predating it, which a viewer then shows as a named workspace.
    public var root: Bool?
    public var sessions: [CatalogSession]

    public init(id: UUID, name: String, tint: String? = nil, tintOn: [String]? = nil, root: Bool? = nil,
                sessions: [CatalogSession]) {
        self.id = id
        self.name = name
        self.tint = tint
        self.tintOn = tintOn
        self.root = root
        self.sessions = sessions
    }
}

/// CatalogTint reads a catalog tint back as a row's: nil when the server sent none or a color this Mac cannot read.
public enum CatalogTint {
    public static func sidebarTint(_ tint: String?, on parts: [String]?) -> SidebarTint? {
        guard let color = tint.flatMap(TintValue.init(rawValue:)) else { return nil }
        return SidebarTint(color: color, parts: Set((parts ?? []).compactMap(TintPart.init(rawValue:))))
    }
}

/// CatalogSnapshot is the whole catalog at `(epoch, rev)`. A new epoch is a restarted server, whose revisions
/// start over and never compare with an earlier epoch's.
public struct CatalogSnapshot: Codable, Equatable, Sendable {
    public var epoch: String
    public var rev: Int
    public var catalogID: UUID
    public var versions: CatalogVersions
    public var workspaces: [CatalogWorkspace]
    /// recent is the server's Recent Closed list, newest first; a server predating it sends none.
    public var recent: [ControlRecentItem]?
    /// panel is a Mac window's sidebar panel, sent only to a viewer whose hello asks for it.
    public var panel: CatalogPanel?

    public init(epoch: String, rev: Int, catalogID: UUID, versions: CatalogVersions, workspaces: [CatalogWorkspace],
                recent: [ControlRecentItem]? = nil, panel: CatalogPanel? = nil) {
        self.epoch = epoch
        self.rev = rev
        self.catalogID = catalogID
        self.versions = versions
        self.workspaces = workspaces
        self.recent = recent
        self.panel = panel
    }
}

/// CatalogPanel is a Mac window's sidebar panel as a viewer shows it: the page to claim with `sidebar.panel.attach`,
/// the header title, the requested height in points, and `reload`, which grows with each reload asked on the Mac.
/// `error` is why the Mac cannot serve the page at all.
public struct CatalogPanel: Codable, Equatable, Sendable {
    public var page: UUID
    public var title: String
    public var height: Int
    public var reload: Int
    public var error: String?

    init(page: UUID, title: String, height: Int, reload: Int, error: String? = nil) {
        self.page = page
        self.title = title
        self.height = height
        self.reload = reload
        self.error = error
    }
}

/// CatalogChange is one structural change, applied in order by `CatalogSnapshot.apply`.
public enum CatalogChange: Equatable, Sendable {
    case workspaceAdded(CatalogWorkspace, index: Int)
    /// workspaceChanged carries the workspace's name and tint; a server predating the tint sends none.
    case workspaceChanged(id: UUID, name: String, tint: String? = nil, tintOn: [String]? = nil)
    case workspaceRemoved(UUID)
    case workspaceOrder([UUID])
    case sessionAdded(CatalogSession, workspace: UUID, index: Int)
    case sessionChanged(CatalogSessionFields)
    case sessionRemoved(UUID)
    /// sessionMoved puts a session into another workspace; the viewer keeps its row.
    case sessionMoved(UUID, workspace: UUID, index: Int)
    case sessionOrder([UUID], workspace: UUID)
    case paneAdded(CatalogPane, session: UUID)
    case paneChanged(CatalogPane, session: UUID)
    case paneRemoved(UUID, session: UUID)
    /// recentChanged replaces the Recent Closed list; an older viewer reads it as an unknown kind and steps past it.
    case recentChanged([ControlRecentItem])
    /// panelChanged replaces the window's sidebar panel, nil when it closed.
    case panelChanged(CatalogPanel?)

    public var kind: String {
        switch self {
        case .workspaceAdded: "workspace.added"
        case .workspaceChanged: "workspace.changed"
        case .workspaceRemoved: "workspace.removed"
        case .workspaceOrder: "workspace.order"
        case .sessionAdded: "session.added"
        case .sessionChanged: "session.changed"
        case .sessionRemoved: "session.removed"
        case .sessionMoved: "session.moved"
        case .sessionOrder: "session.order"
        case .paneAdded: "pane.added"
        case .paneChanged: "pane.changed"
        case .paneRemoved: "pane.removed"
        case .recentChanged: "recent.changed"
        case .panelChanged: "panel.changed"
        }
    }
}

public struct CatalogHello: Codable, Equatable, Sendable {
    public var version: Int
    /// epoch is set on the server's answer, never on the viewer's opening hello.
    public var epoch: String?
    public var versions: CatalogVersions?
    /// pageRows is set on a viewer's opening hello when it shows page rows; an older viewer is sent none.
    public var pageRows: Bool?
    /// window names the Mac window a viewer's opening hello subscribes to; a server's catalog takes none.
    public var window: String?
    /// activity is set on a viewer's opening hello to be sent each session's context, status,
    /// info line and held question.
    public var activity: Bool?
    /// windows is set on a viewer's opening hello to be served every window of a Mac, each wrapped in `window`.
    public var windows: Bool?
    /// panel is set on a viewer's opening hello when it shows a window's sidebar panel; an older viewer is sent none.
    public var panel: Bool?

    public init(version: Int, epoch: String? = nil, versions: CatalogVersions? = nil, pageRows: Bool? = nil,
                window: String? = nil, activity: Bool? = nil, windows: Bool? = nil, panel: Bool? = nil) {
        self.version = version
        self.epoch = epoch
        self.versions = versions
        self.pageRows = pageRows
        self.window = window
        self.activity = activity
        self.windows = windows
        self.panel = panel
    }
}

/// CatalogFrame is one line of the catalog stream. A delta's kind is its change's kind; an unknown kind decodes
/// as `.unknown`, keeping the envelope's epoch and revision so a viewer can step past it, and is never an error.
public enum CatalogFrame: Equatable, Sendable {
    case hello(CatalogHello)
    case snapshot(CatalogSnapshot)
    /// chunk is one base64 slice of an oversized snapshot's JSON; nothing applies until its commit.
    case chunk(index: Int, data: String)
    case commit(epoch: String, rev: Int, chunks: Int)
    case delta(epoch: String, rev: Int, change: CatalogChange)
    case ping
    case ack
    /// refused ends a subscription with the reason to show; a final one stops the viewer's retries.
    case refused(reason: String, final: Bool)
    /// windows lists the windows an all-windows stream serves; one missing from it has no frames to come.
    case windows([CatalogWindowEntry])
    /// window carries one window's own catalog frame on an all-windows stream, in either direction.
    indirect case window(UUID, CatalogFrame)
    case unknown(kind: String, epoch: String?, rev: Int?)
}

extension CatalogFrame {
    /// skipKind is a revision with no change for this viewer: a change to a page row or
    /// a sidebar panel it is not sent.
    public static let skipKind = "catalog.skip"
}

extension CatalogFrame: Codable {
    private enum Keys: String, CodingKey {
        case kind, hello, snapshot, index, data, epoch, rev, chunks, reason, final
        case workspace, session, id, ids, name, pane, identity, tint, tintOn, recent, windows, window, frame, panel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "hello": self = .hello(try container.decode(CatalogHello.self, forKey: .hello))
        case "snapshot": self = .snapshot(try container.decode(CatalogSnapshot.self, forKey: .snapshot))
        case "snapshot.chunk":
            self = .chunk(index: try container.decode(Int.self, forKey: .index), data: try container.decode(String.self, forKey: .data))
        case "snapshot.commit":
            self = .commit(epoch: try container.decode(String.self, forKey: .epoch), rev: try container.decode(Int.self, forKey: .rev),
                           chunks: try container.decode(Int.self, forKey: .chunks))
        case "ping": self = .ping
        case "ack": self = .ack
        case "refused":
            self = .refused(reason: try container.decode(String.self, forKey: .reason), final: try container.decode(Bool.self, forKey: .final))
        case "catalog.windows": self = .windows(try container.decode([CatalogWindowEntry].self, forKey: .windows))
        case "catalog.window":
            self = .window(try container.decode(UUID.self, forKey: .window), try container.decode(CatalogFrame.self, forKey: .frame))
        default:
            guard let change = try Self.change(kind, container) else {
                self = .unknown(kind: kind, epoch: try container.decodeIfPresent(String.self, forKey: .epoch),
                                rev: try container.decodeIfPresent(Int.self, forKey: .rev))
                return
            }
            self = .delta(epoch: try container.decode(String.self, forKey: .epoch), rev: try container.decode(Int.self, forKey: .rev),
                          change: change)
        }
    }

    private static func change(_ kind: String, _ container: KeyedDecodingContainer<Keys>) throws -> CatalogChange? {
        switch kind {
        case "recent.changed":
            return .recentChanged(try container.decode([ControlRecentItem].self, forKey: .recent))
        case "panel.changed":
            return .panelChanged(try container.decodeIfPresent(CatalogPanel.self, forKey: .panel))
        case "workspace.added":
            return .workspaceAdded(try container.decode(CatalogWorkspace.self, forKey: .workspace),
                                   index: try container.decode(Int.self, forKey: .index))
        case "workspace.changed":
            return .workspaceChanged(id: try container.decode(UUID.self, forKey: .id), name: try container.decode(String.self, forKey: .name),
                                     tint: try container.decodeIfPresent(String.self, forKey: .tint),
                                     tintOn: try container.decodeIfPresent([String].self, forKey: .tintOn))
        case "workspace.removed": return .workspaceRemoved(try container.decode(UUID.self, forKey: .id))
        case "workspace.order": return .workspaceOrder(try container.decode([UUID].self, forKey: .ids))
        case "session.added":
            return .sessionAdded(try container.decode(CatalogSession.self, forKey: .session),
                                 workspace: try container.decode(UUID.self, forKey: .workspace),
                                 index: try container.decode(Int.self, forKey: .index))
        case "session.changed": return .sessionChanged(try container.decode(CatalogSessionFields.self, forKey: .session))
        case "session.removed": return .sessionRemoved(try container.decode(UUID.self, forKey: .id))
        case "session.moved":
            return .sessionMoved(try container.decode(UUID.self, forKey: .id), workspace: try container.decode(UUID.self, forKey: .workspace),
                                 index: try container.decode(Int.self, forKey: .index))
        case "session.order":
            return .sessionOrder(try container.decode([UUID].self, forKey: .ids), workspace: try container.decode(UUID.self, forKey: .workspace))
        case "pane.added":
            return .paneAdded(try container.decode(CatalogPane.self, forKey: .pane), session: try container.decode(UUID.self, forKey: .session))
        case "pane.changed":
            return .paneChanged(try container.decode(CatalogPane.self, forKey: .pane), session: try container.decode(UUID.self, forKey: .session))
        case "pane.removed":
            return .paneRemoved(try container.decode(UUID.self, forKey: .identity), session: try container.decode(UUID.self, forKey: .session))
        default: return nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .hello(let hello):
            try container.encode("hello", forKey: .kind)
            try container.encode(hello, forKey: .hello)
        case .snapshot(let snapshot):
            try container.encode("snapshot", forKey: .kind)
            try container.encode(snapshot, forKey: .snapshot)
        case .chunk(let index, let data):
            try container.encode("snapshot.chunk", forKey: .kind)
            try container.encode(index, forKey: .index)
            try container.encode(data, forKey: .data)
        case .commit(let epoch, let rev, let chunks):
            try container.encode("snapshot.commit", forKey: .kind)
            try container.encode(epoch, forKey: .epoch)
            try container.encode(rev, forKey: .rev)
            try container.encode(chunks, forKey: .chunks)
        case .delta(let epoch, let rev, let change):
            try container.encode(change.kind, forKey: .kind)
            try container.encode(epoch, forKey: .epoch)
            try container.encode(rev, forKey: .rev)
            try Self.encode(change, into: &container)
        case .ping: try container.encode("ping", forKey: .kind)
        case .ack: try container.encode("ack", forKey: .kind)
        case .refused(let reason, let final):
            try container.encode("refused", forKey: .kind)
            try container.encode(reason, forKey: .reason)
            try container.encode(final, forKey: .final)
        case .windows(let windows):
            try container.encode("catalog.windows", forKey: .kind)
            try container.encode(windows, forKey: .windows)
        case .window(let window, let frame):
            try container.encode("catalog.window", forKey: .kind)
            try container.encode(window, forKey: .window)
            try container.encode(frame, forKey: .frame)
        case .unknown(let kind, let epoch, let rev):
            try container.encode(kind, forKey: .kind)
            try container.encodeIfPresent(epoch, forKey: .epoch)
            try container.encodeIfPresent(rev, forKey: .rev)
        }
    }

    private static func encode(_ change: CatalogChange, into container: inout KeyedEncodingContainer<Keys>) throws {
        switch change {
        case .workspaceAdded(let workspace, let index):
            try container.encode(workspace, forKey: .workspace)
            try container.encode(index, forKey: .index)
        case .workspaceChanged(let id, let name, let tint, let tintOn):
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
            try container.encodeIfPresent(tint, forKey: .tint)
            try container.encodeIfPresent(tintOn, forKey: .tintOn)
        case .workspaceRemoved(let id), .sessionRemoved(let id): try container.encode(id, forKey: .id)
        case .workspaceOrder(let ids): try container.encode(ids, forKey: .ids)
        case .sessionAdded(let session, let workspace, let index):
            try container.encode(session, forKey: .session)
            try container.encode(workspace, forKey: .workspace)
            try container.encode(index, forKey: .index)
        case .sessionChanged(let fields): try container.encode(fields, forKey: .session)
        case .sessionMoved(let id, let workspace, let index):
            try container.encode(id, forKey: .id)
            try container.encode(workspace, forKey: .workspace)
            try container.encode(index, forKey: .index)
        case .sessionOrder(let ids, let workspace):
            try container.encode(ids, forKey: .ids)
            try container.encode(workspace, forKey: .workspace)
        case .paneAdded(let pane, let session), .paneChanged(let pane, let session):
            try container.encode(pane, forKey: .pane)
            try container.encode(session, forKey: .session)
        case .paneRemoved(let identity, let session):
            try container.encode(identity, forKey: .identity)
            try container.encode(session, forKey: .session)
        case .recentChanged(let items): try container.encode(items, forKey: .recent)
        case .panelChanged(let panel): try container.encodeIfPresent(panel, forKey: .panel)
        }
    }
}

/// CatalogCodec frames the catalog stream as newline-delimited JSON under the presentation stream's frame cap.
public enum CatalogCodec {
    public static let version = 1
    public static let maxFrameBytes = PresentationCodec.maxFrameBytes
    /// chunkBytes is raw snapshot bytes per chunk; base64 grows them by a third and still leaves room under the cap.
    static let chunkBytes = 128 * 1024

    public static func encode(_ frame: CatalogFrame) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(frame)
        guard line.count < maxFrameBytes else { throw PresentationCodec.FrameError.oversize(line.count) }
        line.append(UInt8(ascii: "\n"))
        return line
    }

    public static func decode(_ line: Data) throws -> CatalogFrame {
        guard line.count <= maxFrameBytes else { throw PresentationCodec.FrameError.oversize(line.count) }
        return try JSONDecoder().decode(CatalogFrame.self, from: line)
    }

    /// snapshotFrames is the snapshot as one frame, or as chunks and a commit when one frame would pass the cap.
    public static func snapshotFrames(_ snapshot: CatalogSnapshot) throws -> [CatalogFrame] {
        let whole = CatalogFrame.snapshot(snapshot)
        if (try? encode(whole)) != nil { return [whole] }
        return try chunkFrames(snapshot)
    }

    /// chunkFrames is the snapshot as chunks and a commit whatever its size, for a frame a wrapper pushed past the cap.
    public static func chunkFrames(_ snapshot: CatalogSnapshot) throws -> [CatalogFrame] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)
        var frames: [CatalogFrame] = []
        var offset = 0
        while offset < data.count {
            let end = min(offset + chunkBytes, data.count)
            frames.append(.chunk(index: frames.count, data: data[offset..<end].base64EncodedString()))
            offset = end
        }
        frames.append(.commit(epoch: snapshot.epoch, rev: snapshot.rev, chunks: frames.count))
        return frames
    }
}

/// CatalogChunks gathers an oversized snapshot's chunks and yields it only at a commit that matches them.
public struct CatalogChunks: Sendable {
    public enum Failure: Error, Equatable {
        case outOfOrder(Int)
        case incomplete(expected: Int, got: Int)
        case mismatched
    }

    private var data = Data()
    private var count = 0

    public init() {}

    public mutating func add(index: Int, data slice: String) throws {
        guard index == count, let bytes = Data(base64Encoded: slice) else {
            reset()
            throw Failure.outOfOrder(index)
        }
        data.append(bytes)
        count += 1
    }

    public mutating func commit(epoch: String, rev: Int, chunks: Int) throws -> CatalogSnapshot {
        defer { reset() }
        guard chunks == count else { throw Failure.incomplete(expected: chunks, got: count) }
        let snapshot = try JSONDecoder().decode(CatalogSnapshot.self, from: data)
        guard snapshot.epoch == epoch, snapshot.rev == rev else { throw Failure.mismatched }
        return snapshot
    }

    private mutating func reset() {
        data = Data()
        count = 0
    }
}
