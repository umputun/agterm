import Foundation

/// PresentationSessionPanel asks a viewer to show panes of another session of this origin over the one it follows. The
/// viewer attaches them on its own row's host and endpoint, so no host, path or command travels.
public struct PresentationSessionPanel: Codable, Equatable, Sendable {
    /// job names the slot in `overlay.close`, `.resize`, `.rejected` and `.closed`, as a program's does.
    public var job: String
    public var session: UUID
    public var name: String
    public var panes: [UUID]
    public var axis: SplitAxis
    public var ratio: Double
    public var secondFocused: Bool
    public var sizePercent: Int
    public var width: Int?
    public var height: Int?
    public var follow: Bool
    public var state: PresentationPanelState

    public init(job: String, panel: SessionPanel, sizePercent: Int, points: OverlayPointSize, follow: Bool, state: PresentationPanelState) {
        self.job = job
        session = panel.session
        name = panel.name
        panes = panel.panes.map(\.sourcePane)
        axis = panel.axis
        ratio = panel.ratio
        secondFocused = panel.secondFocused
        self.sizePercent = sizePercent
        width = points.width
        height = points.height
        self.follow = follow
        self.state = state
    }

    public var points: OverlayPointSize { OverlayPointSize(width: width, height: height) }
}

/// PresentationPanelState is what changes on the shown session while the panel is open.
public struct PresentationPanelState: Codable, Equatable, Sendable {
    /// Title holds the title bar's texts before the viewer's own Interface settings hide any of them.
    public struct Title: Codable, Equatable, Sendable {
        public var workspace: String?
        public var session: String
        public var window: String?
        public var context: String?

        public init(workspace: String?, session: String, window: String?, context: String?) {
            self.workspace = workspace
            self.session = session
            self.window = window
            self.context = context
        }
    }

    /// held are the shown panes whose agent question waits on the phone list.
    public var held: [UUID]
    /// title is nil for a panel without a title bar.
    public var title: Title?

    public init(held: Set<UUID>, title: Title?) {
        self.held = held.sorted { $0.uuidString < $1.uuidString }
        self.title = title
    }

    var sanitized: PresentationPanelState {
        var state = self
        state.title = title.map { title in
            var context: String?
            if let raw = title.context, case let .valid(value) = Session.validateContext(raw) { context = value }
            return Title(workspace: title.workspace.map(TerminalText.sanitized), session: TerminalText.sanitized(title.session),
                         window: title.window.map(TerminalText.sanitized), context: context)
        }
        return state
    }
}

public struct PresentationPanelUpdate: Codable, Equatable, Sendable {
    public var job: String
    public var state: PresentationPanelState

    public init(job: String, state: PresentationPanelState) {
        self.job = job
        self.state = state
    }
}

/// PresentationPanelTyped reports the kind of one key pressed in a panel's pane, never the key.
public struct PresentationPanelTyped: Codable, Equatable, Sendable {
    static let handBack = "handback"

    public var job: String
    public var pane: UUID
    /// reason is a string because an unknown case must not fail the decode, which closes the stream.
    public var reason: String

    /// `keystroke` is nil for the key that returned a held question and reached no program.
    public init(job: String, pane: UUID, keystroke: StatusKeystroke?) {
        self.job = job
        self.pane = pane
        reason = keystroke.map { PresentationClearReason($0).rawValue } ?? Self.handBack
    }

    var keystroke: StatusKeystroke? { PresentationClearReason(rawValue: reason)?.keystroke }
}
