import Foundation

extension Session {
    /// The pane's overlay, nil when that pane has none.
    public func paneOverlay(_ pane: OverlayPane) -> PaneOverlay? { self[keyPath: pane.overlaySlot] }

    /// The pane overlay's surface, nil before the factory realizes it or after teardown.
    public func paneOverlaySurface(_ pane: OverlayPane) -> (any TerminalSurface)? {
        self[keyPath: pane.surfaceSlot]
    }

    /// The pane overlay program's exit status, surviving the overlay's close so
    /// `session.overlay.result --pane` can report it; nil until one exits or after the next open on that pane.
    public func paneOverlayExitCode(_ pane: OverlayPane) -> Int? { self[keyPath: pane.exitCodeSlot] }

    /// The panes with an overlay up, ordered left then right — the `paneOverlays` tree read-back source.
    public var openPaneOverlays: [OverlayPane] {
        OverlayPane.allCases.filter { paneOverlay($0) != nil }
    }

    /// Which pane owns keyboard focus RIGHT NOW — the single predicate every pane-scoped cover, zoom and
    /// focus decision derives from, so none of them can disagree about which pane the user is looking at.
    /// `.right` needs `splitFocused` AND a right pane that exists: shown side-by-side (`isSplit`, whose
    /// surface may still be unrealized) or hidden-maximized with a live `splitSurface`. Without the second
    /// term a promoted survivor that momentarily re-raised `splitFocused` would resolve `.right` (the
    /// `activeSurface` idiom); without `isSplit` a freshly shown split whose lazy surface has not realized
    /// yet would resolve `.left` while the user's caret sits in the right pane.
    public var focusedPane: OverlayPane {
        splitFocused && (isSplit || splitSurface != nil) ? .right : .left
    }

    /// The focused pane's overlay pane, nil when that pane's slot is empty or its overlay hidden.
    public var focusedOverlayPane: OverlayPane? {
        let pane = focusedPane
        return paneOverlayVisible(pane) ? pane : nil
    }

    /// Whether the detail pane LAYS THIS PANE OUT at all — the precondition for realizing a surface in it,
    /// since surfaces defer creation until they get a nonzero backing size. Not `deckHostsSurface`, which
    /// also yields a placeholder while zoom or the dashboard owns the slot.
    public func rendersPane(_ pane: OverlayPane) -> Bool {
        content == .terminal && (isSplit || pane == focusedPane)
    }

    /// The panes the detail pane lays out RIGHT NOW, ordered left then right. Derived from the observed
    /// `isSplit`/`splitFocused`, so the deck can watch it for the moment a pane stops being laid out.
    public var renderedPanes: [OverlayPane] {
        OverlayPane.allCases.filter(rendersPane)
    }

    /// Whether ANY host is claiming this pane's overlay slot: the deck lays the pane out, or terminal zoom
    /// targets that overlay surface. The deck is not the only host — while zoom owns a slot `deckHostsSurface`
    /// deliberately returns false for it and the zoom layer mounts the surface instead — and the zoom target
    /// is a claim from the moment it is set, before SwiftUI mounts that layer. `overlay-left`/`overlay-right`
    /// are advertised zoomable as soon as the slot exists (`TerminalZoomSurface.isAvailable`), so a selected
    /// zoom target with a pending host must count.
    public func paneOverlayHosted(_ pane: OverlayPane) -> Bool {
        rendersPane(pane) || TerminalZoomRegistry.shared.targets(sessionID: id, surface: pane.zoomSurface)
    }

    /// Drops a pane overlay that can never come to life: NO host claims its slot AND its terminal was never
    /// realized, so no program was ever started and nothing would ever close the slot —
    /// `session.overlay.result --pane` would answer "overlay still running" forever and `--block` would hang
    /// on it. `openPaneOverlay` only proves the pane renders at REQUEST time; the surface is realized later
    /// by whichever host mounts it, and the pane can stop rendering in between. A REALIZED overlay is left
    /// alone: unmounting its surface keeps the program running and a re-show remounts it. Called wherever
    /// `renderedPanes` or the zoom target can change, so the bad state is torn down instead of described.
    ///
    /// The test is `TerminalSurface.isRealized`, NOT an occupied surface slot: the deck parks the view in the
    /// slot before its terminal is created, and creation defers until the view is sized, so a slot filled in
    /// that gap holds a view with no libghostty surface and no process. `teardownPaneOverlay` frees that
    /// stillborn view too, since a later open on the pane would otherwise reuse it — it is baked with the
    /// RETIRED overlay's command, cwd, and colors.
    @discardableResult public func dropUnrealizedPaneOverlays() -> Bool {
        let stranded = OverlayPane.allCases.filter {
            paneOverlay($0) != nil && !paneOverlayIsHtml($0) && paneOverlaySurface($0)?.isRealized != true
                && !paneOverlayHosted($0)
        }
        stranded.forEach { teardownPaneOverlay($0) }
        return !stranded.isEmpty
    }

    /// The pane whose overlay slot CURRENTLY holds `surface`, nil when neither does. Derived LIVE from slot
    /// occupancy, like `paneRole(forToken:)`: `promotePaneOverlay` moves the right pane's overlay surface
    /// into the LEFT slot without rebuilding it, so its own exit/status/focus callbacks must ask which slot
    /// they now sit in rather than trust the pane captured when the factory built them — a captured `.right`
    /// would close nothing, record the status on a dead slot, and leave the promoted pane covered forever.
    public func paneOverlayRole(of surface: any TerminalSurface) -> OverlayPane? {
        OverlayPane.allCases.first { paneOverlaySurface($0) === surface }
    }

    /// Frees the pane's overlay outright: tears the surface down and clears the slot, the surface, AND the
    /// exit code. Used where the PANE ITSELF goes away, unlike `AppStore.closePaneOverlay`, which keeps the
    /// exit code readable by `session.overlay.result`; here no pane survives to be asked. `teardown()` nils
    /// the surface's store-capturing callbacks, breaking the store/session/surface/closure cycle.
    public func teardownPaneOverlay(_ pane: OverlayPane) {
        let replica = paneOverlay(pane)?.replica
        HtmlOverlayReleases.shared.release(paneOverlay(pane)?.html)
        paneOverlaySurface(pane)?.teardown()
        setPaneOverlay(nil, pane: pane)
        setPaneOverlaySurface(nil, pane: pane)
        setPaneOverlayExitCode(nil, pane: pane)
        if let replica { onReplicaOverlayClosed?(replica.job) }
    }

    /// The pane-slot writers, paired with the `paneOverlay*` readers through `OverlayPane`'s key paths.
    public func setPaneOverlay(_ overlay: PaneOverlay?, pane: OverlayPane) {
        self[keyPath: pane.overlaySlot] = overlay
    }

    public func setPaneOverlaySurface(_ surface: (any TerminalSurface)?, pane: OverlayPane) {
        self[keyPath: pane.surfaceSlot] = surface
    }

    public func setPaneOverlayExitCode(_ code: Int?, pane: OverlayPane) {
        self[keyPath: pane.exitCodeSlot] = code
    }

    /// Frees BOTH pane overlays; the whole-session form of `teardownPaneOverlay(_:)`, called wherever the
    /// session is discarded alongside `teardownOverlaySlot()` for the session-wide slot.
    public func teardownPaneOverlays() {
        OverlayPane.allCases.forEach { teardownPaneOverlay($0) }
    }

    /// Moves the right pane's overlay — slot, surface, and exit code together — into the left slot, following
    /// the split survivor `closePrimaryPane` promotes into the primary pane, so the overlay keeps covering the
    /// same shell. The left slot must already be freed. The surface MOVES rather than being rebuilt, so its
    /// callbacks re-resolve their pane through `paneOverlayRole(of:)` instead of a captured one.
    public func promotePaneOverlay() {
        setPaneOverlay(rightOverlay, pane: .left)
        setPaneOverlaySurface(rightOverlaySurface, pane: .left)
        setPaneOverlayExitCode(rightOverlayExitCode, pane: .left)
        setPaneOverlay(nil, pane: .right)
        setPaneOverlaySurface(nil, pane: .right)
        setPaneOverlayExitCode(nil, pane: .right)
    }
}
