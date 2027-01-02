import Foundation

/// Which pane a pane-scoped overlay covers: one of the split's two, or the scratch over them. A HUD, an ask and a
/// review go to a split pane only, which `init(splitControlName:)` parses.
public enum OverlayPane: String, CaseIterable, Codable, Sendable {
    case left
    case right
    case scratch

    /// Accepts the role and axis aliases of `TerminalZoomSurface` too, so a rejection message names only the
    /// canonical spellings.
    public init?(controlName: String) {
        if controlName == "scratch" {
            self = .scratch
        } else {
            self.init(splitControlName: controlName)
        }
    }

    public init?(splitControlName: String) {
        switch splitControlName {
        case "left", "top", "primary":
            self = .left
        case "right", "bottom", "split":
            self = .right
        default:
            return nil
        }
    }

    /// The three `Session` slots this pane owns, plus its zoom surface — the ONE place the
    /// `left`↔`leftOverlay*` mapping is written. Every reader and writer goes through these key paths, so a
    /// transposed ternary can no longer drive the wrong pane from any of the call sites.
    @MainActor public var overlaySlot: ReferenceWritableKeyPath<Session, PaneOverlay?> {
        switch self {
        case .left: \.leftOverlay
        case .right: \.rightOverlay
        case .scratch: \.scratchOverlay
        }
    }

    @MainActor public var surfaceSlot: ReferenceWritableKeyPath<Session, (any TerminalSurface)?> {
        switch self {
        case .left: \.leftOverlaySurface
        case .right: \.rightOverlaySurface
        case .scratch: \.scratchOverlaySurface
        }
    }

    @MainActor public var exitCodeSlot: ReferenceWritableKeyPath<Session, Int?> {
        switch self {
        case .left: \.leftOverlayExitCode
        case .right: \.rightOverlayExitCode
        case .scratch: \.scratchOverlayExitCode
        }
    }

    /// The zoom surface addressing this pane's overlay (`surface:<id>:overlay-left|overlay-right|overlay-scratch`).
    public var zoomSurface: TerminalZoomSurface {
        switch self {
        case .left: .overlayLeft
        case .right: .overlayRight
        case .scratch: .overlayScratch
        }
    }

    /// The pane itself as the role status and commands name.
    var statusPane: StatusPane {
        switch self {
        case .left: .left
        case .right: .right
        case .scratch: .scratch
        }
    }

    /// The pane itself as a zoom surface, the slot this overlay covers.
    public var paneZoomSurface: TerminalZoomSurface {
        switch self {
        case .left: .primary
        case .right: .split
        case .scratch: .scratch
        }
    }
}

/// One pane's ephemeral overlay — the session-scoped overlay's fields minus the size percent, which a
/// pane overlay never has (it is always full-pane). The surface is stored beside this in the `Pane`,
/// so that `TerminalView` writing it while creating its view does not invalidate that view's host.
public struct PaneOverlay: Equatable, Sendable {
    /// Host identity follows one opening through a swap or promotion, independent of value equality.
    public let mountID = UUID()

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.command == rhs.command && lhs.cwd == rhs.cwd && lhs.backgroundColor == rhs.backgroundColor
            && lhs.wait == rhs.wait && lhs.replica == rhs.replica && lhs.html == rhs.html
            && lhs.hidden == rhs.hidden && lhs.holdsSessionCover == rhs.holdsSessionCover
    }

    /// The command the overlay runs as its process, read by the overlay factory at creation.
    public var command: String
    /// The overlay's working directory, or nil to inherit its pane's through `OverlayLaunchContext.cwd`.
    public var cwd: String?
    /// The overlay's own solid background as `#rrggbb`, nil for the theme default. Per-surface, so two
    /// pane overlays open at once may carry different colors.
    public var backgroundColor: String?
    /// Whether the overlay holds its surface after the command exits (libghostty's "press any key to
    /// close"), instead of closing.
    public var wait: Bool
    /// Set on a viewer when the overlay shows a job running on its origin.
    public var replica: OverlayReplica?
    /// html is the page this overlay shows instead of running `command`, which is then empty and never read.
    public var html: HtmlOverlay?
    /// hidden keeps the overlay running while it covers nothing; a new occupant starts shown.
    public var hidden = false
    /// holdsSessionCover: this overlay opened while the session slot held a program or page, so it draws above
    /// that cover while shown. See `Session.sessionSlotShown`.
    public var holdsSessionCover = false

    public init(command: String, cwd: String? = nil, backgroundColor: String? = nil, wait: Bool = false) {
        self.command = command
        self.cwd = cwd
        self.backgroundColor = backgroundColor
        self.wait = wait
    }

    public init(html: HtmlOverlay, backgroundColor: String? = nil) {
        self.init(command: "", backgroundColor: backgroundColor)
        self.html = html
    }
}
