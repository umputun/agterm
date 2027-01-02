import Foundation
import Observation

public enum TerminalZoomSurface: String, CaseIterable, Codable, Equatable, Sendable {
    case primary = "left"
    case split = "right"
    case scratch
    case overlay
    case overlayLeft = "overlay-left"
    case overlayRight = "overlay-right"
    case overlayScratch = "overlay-scratch"

    public init?(controlName: String) {
        switch controlName {
        case "left", "top", "primary":
            self = .primary
        case "right", "bottom", "split":
            self = .split
        case "scratch":
            self = .scratch
        case "overlay":
            self = .overlay
        case "overlay-left":
            self = .overlayLeft
        case "overlay-right":
            self = .overlayRight
        case "overlay-scratch":
            self = .overlayScratch
        default:
            return nil
        }
    }

    /// The live surface occupying this slot, nil when nothing has been created there. Availability is a
    /// separate question — `isAvailable` answers whether the slot is ADDRESSABLE, which a session can be
    /// while its surface has yet to come up.
    @MainActor public func surface(in session: Session) -> (any TerminalSurface)? {
        switch self {
        case .primary: return session.surface
        case .split: return session.splitSurface
        case .scratch: return session.scratchSurface
        case .overlay: return session.focusedOverlaySurface
        case .overlayLeft: return session.leftOverlaySurface
        case .overlayRight: return session.rightOverlaySurface
        case .overlayScratch: return session.scratchOverlaySurface
        }
    }

    @MainActor public func isAvailable(in session: Session) -> Bool {
        switch self {
        case .primary:
            return session.content == .terminal
        case .split:
            return session.hasSplit || session.splitSurface != nil
        case .scratch:
            return session.scratchActive || session.scratchSurface != nil
        case .overlay:
            // a HUD is NOT addressable: it takes no input, so there is nothing to zoom into, and `tree`
            // already reports the slot as `overlay: false` while one is up — advertising
            // `surface:<id>:overlay` would contradict the same response. `surface.zoom` on it answers
            // "surface not available" through `isTargetValid`. A hidden overlay is not addressable either, so
            // hiding a zoomed one ends the zoom.
            return session.programOverlayVisible
        case .overlayLeft:
            return session.paneOverlayVisible(.left) && !session.paneOverlayIsHtml(.left)
        case .overlayRight:
            return session.paneOverlayVisible(.right) && !session.paneOverlayIsHtml(.right)
        case .overlayScratch:
            return session.paneOverlayVisible(.scratch) && !session.paneOverlayIsHtml(.scratch)
        }
    }

    /// isActive holds for at most one case, which `resolveTarget` relies on; under a page none is. `uncovered` and
    /// `session.focusedPane` carry the exclusivity, so widening either without narrowing the other picks the
    /// wrong target.
    @MainActor public func isActive(in session: Session) -> Bool {
        let uncovered = !session.coverOverlayVisible && !session.scratchActive
        switch self {
        case .primary:
            return session.content == .terminal && uncovered && session.focusedPane == .left && !session.paneOverlayVisible(.left)
        case .split:
            return uncovered && session.focusedPane == .right && !session.paneOverlayVisible(.right)
        case .scratch:
            return !session.coverOverlayVisible && session.scratchActive && !session.paneOverlayVisible(.scratch)
        case .overlay:
            return session.programOverlayVisible
        case .overlayLeft:
            return uncovered && session.focusedPane == .left && session.paneOverlayVisible(.left) && !session.paneOverlayIsHtml(.left)
        case .overlayRight:
            return uncovered && session.focusedPane == .right && session.paneOverlayVisible(.right)
                && !session.paneOverlayIsHtml(.right)
        case .overlayScratch:
            return isVisible(in: session)
        }
    }

    @MainActor public func isVisible(in session: Session) -> Bool {
        switch self {
        case .primary:
            // a pane renders at opacity 0 under its OWN overlay, so the overlay case takes the visibility.
            return Self.paneVisible(.left, in: session) && !session.paneOverlayVisible(.left)
        case .split:
            return Self.paneVisible(.right, in: session) && !session.paneOverlayVisible(.right)
        case .scratch:
            return !session.coverOverlayVisible && session.scratchActive && !session.paneOverlayVisible(.scratch)
        case .overlay:
            return session.programOverlayVisible
        case .overlayLeft:
            return Self.paneVisible(.left, in: session) && session.paneOverlayVisible(.left) && !session.paneOverlayIsHtml(.left)
        case .overlayRight:
            return Self.paneVisible(.right, in: session) && session.paneOverlayVisible(.right)
                && !session.paneOverlayIsHtml(.right)
        case .overlayScratch:
            return !session.coverOverlayVisible && session.scratchActive && session.paneOverlayVisible(.scratch)
                && !session.paneOverlayIsHtml(.scratch)
        }
    }

    /// Whether the detail pane shows that pane at all, ignoring any pane overlay covering it: the layout
    /// question `Session.rendersPane` owns, minus the session-wide covers that hide both panes. A HUD is not
    /// one: the deck leaves the panes lit and clickable around the panel.
    @MainActor private static func paneVisible(_ pane: OverlayPane, in session: Session) -> Bool {
        guard !session.coverOverlayVisible, !session.scratchActive else { return false }
        return session.rendersPane(pane)
    }
}

public struct TerminalSurfaceID: Hashable, Codable, Sendable, RawRepresentable, CustomStringConvertible {
    public let sessionID: UUID
    public let surface: TerminalZoomSurface

    public var rawValue: String {
        "surface:\(sessionID.uuidString):\(surface.rawValue)"
    }

    public var description: String { rawValue }

    public init(sessionID: UUID, surface: TerminalZoomSurface) {
        self.sessionID = sessionID
        self.surface = surface
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "surface",
              let sessionID = UUID(uuidString: String(parts[1])),
              let surface = TerminalZoomSurface(controlName: String(parts[2])) else {
            return nil
        }
        self.sessionID = sessionID
        self.surface = surface
    }
}

public enum TerminalZoomTarget: Equatable, Sendable {
    case session(UUID, TerminalZoomSurface)
    case quick

    public var controlID: String {
        switch self {
        case let .session(sessionID, surface):
            return TerminalSurfaceID(sessionID: sessionID, surface: surface).rawValue
        case .quick:
            return "quick"
        }
    }
}

@Observable
@MainActor
public final class TerminalZoomController {
    public private(set) var target: TerminalZoomTarget?

    @ObservationIgnored public var targetResolver: (() -> TerminalZoomTarget?)?

    public init() {}

    public func toggle() {
        if target != nil {
            target = nil
        } else {
            target = targetResolver?()
        }
    }

    public func set(_ mode: ControlToggleMode, target newTarget: TerminalZoomTarget?) {
        switch mode {
        case .on:
            if let newTarget {
                target = newTarget
            }
        case .off:
            if let newTarget {
                if target == newTarget {
                    target = nil
                }
            } else {
                target = nil
            }
        case .toggle:
            guard let newTarget else {
                target = nil
                return
            }
            target = target == newTarget ? nil : newTarget
        }
    }

    public func clear() {
        target = nil
    }

    /// The surface a bare zoom toggle fills THIS window with. The quick terminal is deliberately absent: it
    /// is one detached panel per app, so it is not a surface any window can zoom, and `.quick` is instead
    /// owned by `QuickTerminalController.isZoomed`.
    public static func resolveTarget(store: AppStore) -> TerminalZoomTarget? {
        guard let session = store.activeSession else { return nil }
        // one source of truth for the active-surface precedence: `isActive(in:)` defines mutually
        // exclusive predicates per case, so the first (only) active one is the zoom target. None is active
        // under a page, which covers a terminal without being one, and a page is nothing to zoom.
        guard let surface = TerminalZoomSurface.allCases.first(where: { $0.isActive(in: session) }) else { return nil }
        return .session(session.id, surface)
    }

    /// Whether a WINDOW's zoom target still exists. `.quick` never reaches a window controller (see
    /// `resolveTarget`), so it can only be a stale value and is always invalid here.
    public static func isTargetValid(_ target: TerminalZoomTarget, in store: AppStore) -> Bool {
        switch target {
        case .quick:
            return false
        case let .session(sessionID, surface):
            guard let session = store.session(withID: sessionID) else { return false }
            return surface.isAvailable(in: session)
        }
    }
}

@MainActor
public final class TerminalZoomRegistry {
    public static let shared = TerminalZoomRegistry()
    private var controllers: [WindowInfo.ID: TerminalZoomController] = [:]

    private init() {}

    public func register(_ id: WindowInfo.ID, controller: TerminalZoomController) {
        controllers[id] = controller
    }

    public func unregister(_ id: WindowInfo.ID) {
        controllers[id] = nil
    }

    public func controller(for id: WindowInfo.ID?) -> TerminalZoomController? {
        guard let id else { return nil }
        return controllers[id]
    }

    /// Whether SOME window's zoom currently targets this session surface — a CLAIM on the slot that stands
    /// from the moment the target is set, before SwiftUI mounts the zoom layer that hosts it. Scanned rather
    /// than looked up: a store carries no window id, and a session is open in exactly one window, so at most
    /// one controller can match. `Session.paneOverlayHosted` reads it, since the deck deliberately hands the
    /// zoomed slot over (`deckHostsSurface`) and is therefore not the whole answer to "who hosts this".
    public func targets(sessionID: UUID, surface: TerminalZoomSurface) -> Bool {
        controllers.values.contains { $0.target == .session(sessionID, surface) }
    }
}
