import agtermCore
import GhosttyKit
import SwiftUI

/// GeometryReader can run after close. A later open can even have the same command.
@MainActor
struct PaneOverlayMount {
    let pane: OverlayPane
    let overlay: PaneOverlay

    init?(_ pane: OverlayPane, in session: Session) {
        guard let overlay = session.paneOverlay(pane), overlay.html == nil else { return nil }
        self.pane = pane
        self.overlay = overlay
    }

    func isCurrent(in session: Session) -> Bool {
        session.paneOverlay(pane)?.mountID == overlay.mountID
    }
}

/// Bridges one session's libghostty surface (a `GhosttySurfaceView`) into SwiftUI.
///
/// The surface is owned by the `Session` (`session.surface`), not the representable: `makeNSView` returns
/// the cached view, creating it through the app-supplied `makeSurface` factory on first display, and
/// `dismantleNSView` is a no-op so the surface (and its shell) survives view churn across session switches.
/// Only an explicit `teardown()` frees it.
///
/// The detail pane keeps every session's `TerminalView` mounted (a deck), toggling visibility + `isActive`
/// on selection rather than swapping by `.id`, so a switch never dismantles/re-hosts the surface NSView —
/// a re-host invalidates the Metal drawable and flickers.
///
/// The hovered-link label is drawn over the surface inside this view, so it never changes the shape of the
/// split or deck around it.
struct TerminalView: View {
    let session: Session
    let surfaceKeyPath: ReferenceWritableKeyPath<Session, (any TerminalSurface)?>
    let makeSurface: (Session) -> GhosttySurfaceView
    var paneOverlay: PaneOverlayMount?
    var panelPane: UUID?
    var isActive = true
    var deckVisible = true
    var reportsFocusChange = true
    var viewOnly = false
    var onScreen: Bool?
    @State private var linkHover = LinkHoverModel()

    var body: some View {
        TerminalSurfaceHost(session: session, surfaceKeyPath: surfaceKeyPath, makeSurface: makeSurface, paneOverlay: paneOverlay,
                            panelPane: panelPane, isActive: isActive, deckVisible: deckVisible, reportsFocusChange: reportsFocusChange, viewOnly: viewOnly,
                            onScreen: onScreen, linkHover: linkHover)
            .overlay(alignment: .bottomLeading) { LinkHoverLabel(model: linkHover) }
    }
}

private struct TerminalSurfaceHost: NSViewRepresentable {
    let session: Session
    /// Which surface slot this view binds to: the primary `\.surface` or the split
    /// `\.splitSurface`. Lets one representable host either pane.
    let surfaceKeyPath: ReferenceWritableKeyPath<Session, (any TerminalSurface)?>
    /// Lazily creates a `GhosttySurfaceView` for the session and stores it in the slot.
    /// Supplied by the app target (a primary or split factory).
    let makeSurface: (Session) -> GhosttySurfaceView
    let paneOverlay: PaneOverlayMount?
    /// panelPane is the session panel's pane this hosts; once it left, a late mount must start no attachment.
    let panelPane: UUID?
    /// Whether this is the active (visible) pane in the deck. Every session's surface stays mounted, so
    /// a view only auto-grabs focus when active — otherwise every mounted pane would fight for it.
    var isActive = true
    /// Whether this pane is on-screen (its session selected and not hidden by a full overlay/scratch). UNLIKE
    /// `isActive` it is NOT split-focus-gated — both panes of a visible split are `deckVisible`. Drives the
    /// drag-type (un)registration, so a file drop can't land on an invisible background surface.
    var deckVisible = true
    /// False for the terminal-zoom host: zoom reparenting/focus must not mutate session state such as
    /// `splitFocused`, but libghostty should still receive normal focus updates.
    var reportsFocusChange = true
    /// True for the view-only dashboard grid cell: the surface renders but takes NO mouse or keyboard input,
    /// so it never grabs first responder from the dashboard's key-catcher. `.allowsHitTesting(false)` alone
    /// doesn't stop AppKit routing a click to the NSView, so the surface itself refuses hits + first responder.
    var viewOnly = false
    /// Whether this host paints on screen when that differs from `deckVisible` — wider for dashboard cells
    /// and for panes under the quick terminal, whose `holdsKey`
    /// term is focus ownership, not visibility. nil follows `deckVisible` (the zoom host, where they agree).
    var onScreen: Bool?
    let linkHover: LinkHoverModel

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        if let paneOverlay, !paneOverlay.isCurrent(in: session) { return NSView() }
        if let panelPane, session.panelIndex(panelPane) == nil { return NSView() }
        let view = (session[keyPath: surfaceKeyPath] as? GhosttySurfaceView) ?? makeSurface(session)
        view.hostClaim = context.coordinator
        session[keyPath: surfaceKeyPath] = view
        linkHover.adopt(view)
        view.focusSession = session
        // before the view attaches: gate the overlay/scratch auto-focus to the active slot so a background
        // session's overlay can't grab first responder during its initial createSurface.
        view.deckActive = isActive && !view.askBlocksFocus
        view.deckVisible = deckVisible
        view.deckOnScreen = onScreen ?? deckVisible
        view.suppressFocusChange = !reportsFocusChange
        view.viewOnly = viewOnly
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // the outgoing host can still update after another host mounts the same surface
        guard let nsView = nsView as? GhosttySurfaceView, nsView.hostClaim === context.coordinator else { return }
        // keep the auto-focus gate in sync with selection, set BEFORE createSurface (which fires the overlay
        // auto-focus) so a background slot never starts the focus-grab retry.
        nsView.focusSession = session
        linkHover.adopt(nsView)
        nsView.deckActive = isActive && !nsView.askBlocksFocus
        nsView.deckVisible = deckVisible
        nsView.deckOnScreen = onScreen ?? deckVisible
        nsView.suppressFocusChange = !reportsFocusChange
        nsView.viewOnly = viewOnly
        // makeNSView may have run before the view had a sized window; createSurface is idempotent (guards
        // surface == nil and a non-zero backing size). synchronous on purpose: a deferred next-tick create
        // races the layout and gives the surface a stale size.
        nsView.createSurface()
        guard nsView.deckActive else {
            // hidden deck pane: drop the focus latch so it re-grabs when next active, and never hold first
            // responder while hidden — the active pane needs it, and a background pane that still looks
            // "focused" wrongly suppresses its own OSC 9 desktop notification.
            context.coordinator.didFocus = false
            if let window = nsView.window, window.firstResponder === nsView { window.makeFirstResponder(nil) }
            return
        }
        focusIfNeeded(nsView, coordinator: context.coordinator)
    }

    /// Grabs first responder for this session's surface only when it is the natural focus target, so
    /// unrelated detail-pane re-renders (window resize, observable invalidations) don't steal focus.
    ///
    /// Focus is taken once, when the representable first attaches to a window (each terminal host carries
    /// stable session + surface identity, so replacing the hosted surface makes a fresh representable). Later
    /// updates leave it alone unless the surface already holds it, and never grab it while a text field editor
    /// is first responder, so editing a sidebar rename survives a re-render. `mouseDown` covers the rest.
    private func focusIfNeeded(_ nsView: GhosttySurfaceView, coordinator: Coordinator) {
        guard let window = nsView.window else { return }
        // a closing session's entry can update once more after the store tore its surface down, still
        // carrying `isActive`; grabbing there leaves the keyboard on a dead pane instead of the reselected one.
        guard !nsView.isDestroyed else { return }
        guard !nsView.askBlocksFocus else { return }
        if window.firstResponder === nsView { return }
        // don't steal focus from an active text field editor (a sidebar rename); its editor is an NSText.
        if KeyboardMonitor.editsText(window.firstResponder) || GhosttySurfaceView.paletteOwnsFocus(in: window) { return }
        guard !coordinator.didFocus else { return }
        coordinator.didFocus = true
        window.makeFirstResponder(nsView)
    }

    static func dismantleNSView(_: NSView, coordinator _: Coordinator) {
        // no-op: the surface outlives the representable; only an explicit teardown() may free it.
    }

    /// Tracks whether this representable already claimed first responder, so focus is grabbed on first
    /// attach only, not on every `updateNSView`.
    final class Coordinator {
        var didFocus = false
    }
}
