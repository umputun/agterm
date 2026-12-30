import Foundation

/// Block is what a pane or its overlay shows.
@MainActor
enum Block {
    case terminal(TerminalBlock)
    case page(HtmlOverlay)
}

/// Pane is one side of a `PaneSplit`: its own content and the overlay covering it, which move together. The content is
/// always a terminal for now: nothing here can make a page the base of a pane.
@MainActor
struct Pane {
    private(set) var content: Block
    var overlay = OverlaySlot()

    init(terminal: TerminalBlock) {
        content = .terminal(terminal)
    }

    var terminal: TerminalBlock {
        guard case .terminal(let block) = content else { preconditionFailure("a pane's base content is a terminal") }
        return block
    }

    /// replaceTerminal leaves the overlay up over the new terminal.
    mutating func replaceTerminal(_ block: TerminalBlock) {
        content = .terminal(block)
    }
}

/// OverlaySlot is what covers one pane, or nothing. A program's surface lives in its `TerminalBlock`, whose id names no
/// pane or daemon.
@MainActor
struct OverlaySlot {
    private(set) var content: Block?
    /// exitCode outlives the overlay, for `session.overlay.result`.
    var exitCode: Int?
    private var mountID = UUID()
    private var backgroundColor: String?
    private var replica: OverlayReplica?
    private var hidden = false
    private var holdsSessionCover = false

    init() {}

    var terminal: TerminalBlock? {
        guard case .terminal(let block)? = content else { return nil }
        return block
    }

    /// overlay is the occupant as callers read and write it.
    var overlay: PaneOverlay? {
        guard let content else { return nil }
        var overlay: PaneOverlay
        switch content {
        case .terminal(let block):
            overlay = PaneOverlay(mountID: mountID, command: block.initialCommand ?? "", cwd: block.initialCwd,
                                  backgroundColor: backgroundColor, wait: block.commandWait)
        case .page(let page):
            overlay = PaneOverlay(mountID: mountID, command: "", cwd: nil, backgroundColor: backgroundColor, wait: false)
            overlay.html = page
        }
        overlay.replica = replica
        overlay.hidden = hidden
        overlay.holdsSessionCover = holdsSessionCover
        return overlay
    }

    /// set updates the occupant in place, surface included, when `overlay` is the same opening, and otherwise replaces
    /// it. The exit code stays.
    mutating func set(_ overlay: PaneOverlay?) {
        guard let overlay else {
            let code = exitCode
            self = OverlaySlot()
            exitCode = code
            return
        }
        if let page = overlay.html {
            content = .page(page)
        } else {
            let block = mountID == overlay.mountID ? terminal ?? TerminalBlock() : TerminalBlock()
            block.initialCommand = overlay.command
            block.initialCwd = overlay.cwd
            block.commandWait = overlay.wait
            content = .terminal(block)
        }
        mountID = overlay.mountID
        backgroundColor = overlay.backgroundColor
        replica = overlay.replica
        hidden = overlay.hidden
        holdsSessionCover = overlay.holdsSessionCover
    }
}
