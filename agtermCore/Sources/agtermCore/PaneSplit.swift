import Foundation
import Observation

/// PaneSplit is a session's pane layout, kept for the session's whole life: its main pane, an optional second and the
/// scratch over both. A page in the main pane is the whole layout: a second terminal or a scratch is refused.
@Observable
@MainActor
final class PaneSplit {
    /// State is whether the split is open and on screen. A closed one with a second terminal is prepared: it is no split
    /// to the user, a save or another host yet. A hidden one is open but off screen, and may never have been shown.
    enum State {
        case closed, visible, hidden
    }

    // observed through the projections below: a page's load or search report must not wake readers of the terminals
    @ObservationIgnored private var firstPane: Pane
    @ObservationIgnored private var secondPane: Pane?
    /// scratchPane takes no part in a swap or promotion. Its block's `id` is a placeholder nothing may address: the
    /// scratch is known by its surface's token or `Session.scratchClientIdentity`.
    @ObservationIgnored private var scratchPane: Pane?
    /// state is `closed` whenever there is no second terminal.
    private(set) var state = State.closed
    var axis: SplitAxis = .leftRight
    var focused = false
    @ObservationIgnored var ratio: Double?

    var first: TerminalBlock? {
        access(keyPath: \.first)
        return firstPane.terminal
    }
    var second: TerminalBlock? {
        access(keyPath: \.second)
        return secondPane?.terminal
    }
    var firstOverlay: PaneOverlay? {
        access(keyPath: \.firstOverlay)
        return firstPane.overlay
    }
    var secondOverlay: PaneOverlay? {
        access(keyPath: \.secondOverlay)
        return secondPane?.overlay
    }
    var scratchOverlay: PaneOverlay? {
        access(keyPath: \.scratchOverlay)
        return scratchPane?.overlay
    }

    var untrackedFirst: TerminalBlock? { firstPane.terminal }
    var untrackedSecond: TerminalBlock? { secondPane?.terminal }
    var untrackedScratch: TerminalBlock? { scratchPane?.terminal }

    /// isPage is fixed for the layout's life, so reading it needs no observation.
    var isPage: Bool { firstPane.page != nil }
    /// firstIdentity is the main terminal's identity, or a page's placeholder.
    var firstIdentity: UUID {
        access(keyPath: \.first)
        switch firstPane.content {
        case .terminal(let block): return block.id
        case .page(let block): return block.placeholderIdentity
        }
    }

    var page: HtmlOverlay? {
        access(keyPath: \.page)
        return firstPane.page?.page
    }
    /// hasPage changes only as a page arrives or leaves, so its readers sleep through the page's own reports.
    var hasPage: Bool {
        access(keyPath: \.hasPage)
        return firstPane.page?.page != nil
    }
    var pageCwd: String? {
        access(keyPath: \.pageCwd)
        return firstPane.page?.cwd
    }
    var pageBackgroundColor: String? { firstPane.page?.backgroundColor }

    init(first: Block, second: TerminalBlock? = nil) {
        firstPane = Pane(content: first)
        secondPane = firstPane.page == nil ? second.map { Pane(content: .terminal($0)) } : nil
    }

    func setPage(_ page: HtmlOverlay?) {
        guard var block = firstPane.page, block.page != page else { return }
        let arrivesOrLeaves = (block.page == nil) != (page == nil)
        block.page = page
        withMutation(keyPath: \.page) { firstPane.content = .page(block) }
        if arrivesOrLeaves { withMutation(keyPath: \.hasPage) {} }
    }

    func setPageCwd(_ cwd: String) {
        guard var block = firstPane.page, block.cwd != cwd else { return }
        block.cwd = cwd
        withMutation(keyPath: \.pageCwd) { firstPane.content = .page(block) }
    }

    func setPageBackgroundColor(_ color: String?) {
        guard var block = firstPane.page else { return }
        block.backgroundColor = color
        firstPane.content = .page(block)
    }

    func prepare(_ block: TerminalBlock) {
        guard !isPage else { return }
        precondition(secondPane == nil, "the session already has a split terminal")
        withMutation(keyPath: \.second) { secondPane = Pane(content: .terminal(block)) }
    }

    /// Install a fully configured terminal before publishing the open state. Restores and remote
    /// layouts can start hidden without first showing the pane or taking keyboard focus.
    func install(_ block: TerminalBlock, shown: Bool, axis: SplitAxis, focused: Bool = false) {
        guard !isPage else { return }
        precondition(secondPane == nil, "the session already has a split terminal")
        self.axis = axis
        self.focused = focused
        withMutation(keyPath: \.second) { secondPane = Pane(content: .terminal(block)) }
        move(to: shown ? .visible : .hidden)
    }

    func show() { move(to: .visible) }

    func hide() {
        if _state == .visible { move(to: .hidden) }
    }

    /// open makes a prepared split hidden, and leaves an open one as it is.
    func open() {
        if _state == .closed { move(to: .hidden) }
    }

    /// close leaves the second terminal prepared.
    func close() { move(to: .closed) }

    /// replaceFirst puts another terminal in the main pane, under the same overlay.
    func replaceFirst(_ block: TerminalBlock) {
        guard !isPage else { return }
        withMutation(keyPath: \.first) { firstPane.content = .terminal(block) }
    }

    func swap() {
        guard let next = secondPane else { return }
        replacePanes(first: next, second: firstPane)
    }

    /// promote drops the first pane for the second, closing the split before an observer can see one pane twice.
    /// The first pane's overlay must be torn down already.
    func promote() {
        guard let survivor = secondPane else { return }
        close()
        replacePanes(first: survivor, second: nil)
    }

    /// release drops the second pane, whose overlay must be torn down already.
    func release() {
        guard let released = secondPane else { return }
        close()
        withMutation(keyPath: \.second) { secondPane = nil }
        if released.overlay != nil { withMutation(keyPath: \.secondOverlay) {} }
    }

    /// installScratch makes room for a scratch and answers its terminal, nil on a page. It tells no observer, since a
    /// view stores the scratch's surface while it updates, and a new pane has no overlay to report.
    @discardableResult
    func installScratch() -> TerminalBlock? {
        guard !isPage else { return nil }
        if scratchPane == nil { scratchPane = Pane(content: .terminal(TerminalBlock())) }
        return scratchPane?.terminal
    }

    /// releaseScratch drops the scratch pane, whose overlay must be torn down already.
    func releaseScratch() {
        guard let released = scratchPane else { return }
        scratchPane = nil
        if released.overlay != nil { withMutation(keyPath: \.scratchOverlay) {} }
    }

    /// setOverlay changes what covers `pane`, waking its readers only for a new opening or a changed value. A pane that
    /// does not exist takes nothing.
    func setOverlay(_ overlay: PaneOverlay?, pane: OverlayPane) {
        guard let current = self.pane(pane) else { return }
        // equality leaves out the mount ID
        if current.overlay == overlay, current.overlay?.mountID == overlay?.mountID {
            return storeOverlay(overlay, pane: pane)
        }
        switch pane {
        case .left: withMutation(keyPath: \.firstOverlay) { storeOverlay(overlay, pane: pane) }
        case .right: withMutation(keyPath: \.secondOverlay) { storeOverlay(overlay, pane: pane) }
        case .scratch: withMutation(keyPath: \.scratchOverlay) { storeOverlay(overlay, pane: pane) }
        }
    }

    private func storeOverlay(_ overlay: PaneOverlay?, pane: OverlayPane) {
        switch pane {
        case .left: firstPane.setOverlay(overlay)
        case .right: secondPane?.setOverlay(overlay)
        case .scratch: scratchPane?.setOverlay(overlay)
        }
    }

    func overlaySurface(_ pane: OverlayPane) -> (any TerminalSurface)? { self.pane(pane)?.overlaySurface }

    /// setOverlaySurface is unobserved, since a view assigns its surface while it updates.
    func setOverlaySurface(_ surface: (any TerminalSurface)?, pane: OverlayPane) {
        switch pane {
        case .left: firstPane.setOverlaySurface(surface)
        case .right: secondPane?.setOverlaySurface(surface)
        case .scratch: scratchPane?.setOverlaySurface(surface)
        }
    }

    func overlayExitCode(_ pane: OverlayPane) -> Int? { self.pane(pane)?.overlayExitCode }

    /// setOverlayExitCode is unobserved and needs no overlay: a program that ran on a viewer leaves its code here.
    func setOverlayExitCode(_ code: Int?, pane: OverlayPane) {
        switch pane {
        case .left: firstPane.overlayExitCode = code
        case .right: secondPane?.overlayExitCode = code
        case .scratch: scratchPane?.overlayExitCode = code
        }
    }

    private func pane(_ pane: OverlayPane) -> Pane? {
        switch pane {
        case .left: firstPane
        case .right: secondPane
        case .scratch: scratchPane
        }
    }

    /// replacePanes stores both panes at once, so no observer sees one pane twice. Observers run synchronously: one of
    /// the second pane already sees the new first.
    private func replacePanes(first: Pane, second: Pane?) {
        let movesOverlay = firstPane.overlay != nil || secondPane?.overlay != nil
        withMutation(keyPath: \.first) {
            firstPane = first
            secondPane = second
        }
        withMutation(keyPath: \.second) {}
        guard movesOverlay else { return }
        withMutation(keyPath: \.firstOverlay) {}
        withMutation(keyPath: \.secondOverlay) {}
    }

    private func move(to state: State) {
        guard _state != state else { return }
        precondition(state == .closed || secondPane != nil, "an open split needs a second terminal")
        self.state = state
    }
}
