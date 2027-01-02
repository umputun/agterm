import Foundation

/// Pane is one terminal place of a `PaneSplit`, or its page: the content and the overlay covering it, which move together.
@MainActor
struct Pane {
    var content: Block
    private(set) var overlay: PaneOverlay?
    private(set) var overlaySurface: (any TerminalSurface)?
    /// overlayExitCode outlives the overlay, for `session.overlay.result`.
    var overlayExitCode: Int?

    init(content: Block) {
        self.content = content
    }

    var terminal: TerminalBlock? {
        guard case .terminal(let block) = content else { return nil }
        return block
    }

    var page: PageBlock? {
        guard case .page(let block) = content else { return nil }
        return block
    }

    /// setOverlay keeps the surface only for the same opening, and never under a page.
    mutating func setOverlay(_ new: PaneOverlay?) {
        if new?.mountID != overlay?.mountID || new?.html != nil { overlaySurface = nil }
        overlay = new
    }

    /// setOverlaySurface drops `surface` when no program overlay is up to own it.
    mutating func setOverlaySurface(_ surface: (any TerminalSurface)?) {
        guard let overlay, overlay.html == nil else { return }
        overlaySurface = surface
    }
}
