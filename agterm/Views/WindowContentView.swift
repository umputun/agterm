import agtermCore
import AppKit
import SwiftUI

/// Window-local handoff from picker dismissal to the window becoming frontmost: a background window must
/// not claim first responder, yet its removed picker field cannot remain the responder.
struct PickFocusRestorationState {
    private(set) var isDeferred = false

    mutating func pickerResolved(isFrontmost: Bool) -> Bool {
        isDeferred = !isFrontmost
        return isFrontmost
    }

    mutating func windowBecameFrontmost(pickPending: Bool) -> Bool {
        guard isDeferred, !pickPending else { return false }
        isDeferred = false
        return true
    }
}

/// The per-window UI: sidebar + active session terminal, plus the quick-terminal / palette / switcher
/// overlays. `ContentView` resolves the store and hands in the non-optional `AppStore` the bindings need.
struct WindowContentView: View {
    let windowID: WindowInfo.ID
    @Bindable var store: AppStore
    let library: WindowLibrary
    let makeSurface: (Session) -> GhosttySurfaceView
    let makeSplitSurface: (Session) -> GhosttySurfaceView
    /// nil builds the session-wide overlay surface, `left`/`right` the pane-scoped one reading that pane's slot.
    let makeOverlaySurface: (Session, OverlayPane?) -> GhosttySurfaceView
    let makeScratchSurface: (Session) -> GhosttySurfaceView
    let captureOnExit: AppDelegate.ExitCapture?
    let actions: AppActions
    let palette: PaletteController
    let sessionSwitcher: SessionSwitcher
    /// Mirrors `WindowAppearance`'s other opaque-forcing condition; SwiftUI keeps it current by itself.
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// The app's one quick terminal, which lives in its own detached panel rather than in any window. Read
    /// here so the deck's gates still follow its visibility — a panel with key steals it from every window,
    /// not just this one. `agtermApp` owns its providers.
    var quickTerminal: QuickTerminalController { .shared }
    /// Window-level zoom: rehosts the visible terminal surface above the sidebar, titlebar,
    /// palettes and switcher until toggled off.
    @State var terminalZoom = TerminalZoomController()
    /// View-only grid of reparented member surfaces, registered in `DashboardControllerRegistry` on appear so
    /// the socket drives it; `+Dashboard` owns the overlay branch, deck yield, font override and lifecycle.
    @State var dashboard = DashboardController()
    /// Per-window native picker on the shared palette view, registered for control-socket lookup while this
    /// window is mounted; unlike `palette`, its pending state is window-scoped.
    @State var pick = PickController()
    /// Tracks this view's balanced auto-follow suppression so window teardown can release it even when
    /// SwiftUI removes the observer before the pick controller publishes its cancellation.
    @State private var pickSuppressesAutoFollow = false
    /// Defers picker focus restoration when a control request resolves in a background window. The
    /// always-mounted frontmost observer consumes it without activating or ordering that window.
    @State private var pickFocusRestoration = PickFocusRestorationState()
    /// The terminal background color, the quick terminal's opaque backing. This and every mirror below track
    /// the non-observable `GhosttyApp`, refreshed on `.agtermAppearanceChanged` so Settings applies live.
    @State var terminalColor: Color = WindowContentView.resolvedTerminalColor()
    /// `normal` shows the cwd subtitle, `compact` collapses the title bar to a single line, `hidden` drops
    /// the row (and the traffic lights) for a full-bleed terminal.
    @State var toolbarMode: ToolbarMode = WindowContentView.resolvedToolbarMode()
    /// How strongly the mute wash fades the text of a terminal that does not hold focus (0...10).
    @State private var inactivePaneMute: Int = WindowContentView.resolvedInactivePaneMute()
    /// The window's saved background opacity, which scales the mute wash — see `muteWashOpacity`.
    @State private var windowOpacity: Double = WindowContentView.resolvedWindowOpacity()
    @State private var ignoreReduceTransparency: Bool = WindowContentView.resolvedIgnoreReduceTransparency()
    /// Whether THIS window is in native fullscreen, where AppKit renders it opaque whatever the saved
    /// opacity says. Per-window, so it cannot ride the app-global mirrors.
    @State private var windowFullscreen = false
    /// Live pointer/drag state for `sidebarDivider`'s grab handle, read by its deferred cursor re-assert.
    @State private var dividerHovered = false
    @State private var dividerDragging = false
    /// How much lighter/darker the sidebar background is than the terminal (0...10, 5 = neutral). Drives
    /// `sidebarTintWash`.
    @State var sidebarShift: Int = WindowContentView.resolvedSidebarShift()
    /// The terminal theme's foreground, used for the chrome text (title bar text + buttons, sidebar bottom
    /// bar) so non-terminal text tracks the theme.
    @State var chromeText: Color = WindowContentView.resolvedChromeText()
    @State private var sidebarColumnHeight: CGFloat = 0
    @State private var sidebarFooterHeight: CGFloat = 0
    @State var splitDividerColor: NSColor = GhosttyApp.shared.splitDividerColor
    /// When true the title bar shows the attention bell.
    @State var attentionButtonEnabled: Bool = WindowContentView.resolvedAttentionButtonEnabled()
    /// The title-bar / sidebar-footer chrome the user hid in Settings ▸ Interface, read by `shows(_:)`.
    @State var hiddenInterfaceElements: Set<InterfaceElement> = WindowContentView.resolvedHiddenInterfaceElements()
    /// Whether the recent-sessions popover (the mouse form of the Ctrl-Tab switcher) is shown, anchored on
    /// the title-bar clock button. Non-private so `+RecentSessions`'s button/rows can toggle it.
    @State var recentSessionsShown = false
    /// Whether the attention popover (the mouse equivalent of the ⌃⇧I attention palette) is shown, anchored
    /// on the title-bar bell. Non-private so the `+RecentSessions` extension's bell/rows can toggle it.
    @State var attentionPopoverShown = false
    /// The attention popover's measured row-stack height, 0 until its preference lands; the popover sizes to
    /// it up to a cap so a long cross-window list scrolls instead of running off the screen.
    @State var attentionRowsHeight: Double = 0
    @State var snoozedPopoverShown = false
    @State var snoozedRowsHeight: Double = 0
    /// Whether the custom-commands popover (the mouse form of the ⌃⇧O palette) is shown, anchored on its
    /// title-bar button. Non-private so the `+CustomCommands` extension's button/rows can toggle it.
    @State var customCommandsShown = false
    /// Sidebar width and visibility live on the per-window `AppStore`, persisted in `Snapshot` and shared
    /// with the toolbar button, View menu, palette and the `sidebar` control command.
    /// Height of the custom titlebar row: title + cwd normal, one short line compact, zero hidden (an
    /// invisible drag strip, terminal full-bleed). The split content is inset by this.
    var titlebarHeight: CGFloat {
        switch toolbarMode {
        case .normal: return 48
        case .compact: return 30
        case .hidden: return 0
        }
    }

    var body: some View {
        let layers = ZStack(alignment: .top) {
            // the AppKit HSplitView overruns into the titlebar and steals header clicks, so the deck stays
            // inset below it; kept mounted while zoomed so background sessions and overlays still realize.
            alwaysMountedSplitLayer
            if let zoomTarget = terminalZoom.target {
                terminalZoomLayer(zoomTarget)
                    .zIndex(10)
                zoomTitlebar
                    .zIndex(11)
            } else {
                // overlays sit BELOW the titlebar, inset by its height: a body-level `.overlay`'s scrim
                // composites over the titlebar (backing hidden for translucency) and seams the non-compact one.
                windowOverlayLayer
                    .padding(.top, titlebarHeight)
                    .zIndex(1)
                if dashboard.isOpen {
                    // view-only modal like zoom: a stripped bar so titlebar buttons can't steal the key
                    // catcher's first responder (stranding Esc) or drive actions behind the grid.
                    dashboardTitlebar
                        .zIndex(2)
                } else {
                    customTitlebar
                        .zIndex(2)
                }
            }
            // the picker is the window's topmost modal: it stays visible and interactive even when terminal
            // zoom or the dashboard was already active when the request arrived.
            pickPaletteOverlay
                .padding(.top, titlebarHeight)
                .zIndex(20)
        }
        // a window modal is SwiftUI drawn over the terminals and pages, a zoomed one included, which HudLinkClick's
        // event monitor and AppKit's drag lookup cannot see
        .background { if chromeCovered { HudClickCover() } }
        .overlayPreferenceValue(AskAnchorPreferenceKey.self) { anchors in
            askDialogOverlay(anchors).zIndex(20)
                .allowsHitTesting(pick.pendingAsk != nil)
        }
        // with the title bar hidden (.hiddenTitleBar), pull our header to the very top so the traffic
        // lights overlay it as one row; no system title bar is left to clip the content.
        .ignoresSafeArea(.container, edges: .top)

        let observedLayers = layers
        // re-tint the sidebar after a collapse/expand: the re-attached NSScrollView comes back with a
        // default (lighter) background until the next WindowAppearance sync; nudge that sync now.
        .onChange(of: store.sidebarVisible) { _, visible in
            if visible {
                DispatchQueue.main.async { NotificationCenter.default.post(name: .agtermAppearanceChanged, object: nil) }
            } else {
                // hiding mid-drag (⌘⌃S, the palette, `sidebar hide`, inactive-window auto-hide) removes the
                // divider and cancels its gesture without `onEnded`, so these would stay latched on this
                // view: ↔ would survive the next hover exit and the arrow would never be restored.
                dividerHovered = false
                dividerDragging = false
            }
        }
        // on quick-terminal hide refocus the active session, unless this window's zoom owns focus. The panel
        // is app-level so every open window sees the change; `actions` targets the FRONTMOST window, so the
        // frontmost check keeps a background window from moving focus on its behalf.
        .onChange(of: quickTerminal.isVisible) { _, visible in
            guard !visible, isFrontmost, terminalZoom.target == nil else { return }
            actions.focusActiveSession()
        }
        .onChange(of: terminalZoom.target) { old, new in
            handleZoomTargetChange(old: old, new: new)
            closeDashboardIfZoomActive(new)
        }
        // open/close drives the modal lifecycle + auto-follow pause; the font key (members + mode) drives the
        // transient font override, so a re-open with a new mode re-sizes too; the id set prunes closed members.
        .onChange(of: dashboard.isOpen) { _, isOpen in
            handleDashboardOpenChange(isOpen)
        }
        .onChange(of: dashboardFontKey) { _, _ in
            handleDashboardFontChange()
        }
        .onChange(of: dashboardValidMembers) { _, _ in
            reconcileDashboardMembers()
        }
        // editor-overlay reload hooks must stay mounted while terminal zoom replaces the normal deck.
        .onChange(of: openOverlaySessionIDs) { old, new in
            handleClosedEditorOverlays(previousOpenOverlaySessionIDs: old, currentOpenOverlaySessionIDs: new)
        }

        observedLayers
        // a palette owns the keyboard: suppress auto-follow while it is open so an armed idle jump can't
        // reshuffle the selection under it and an action-palette run hit the wrong session.
        .onChange(of: palette.mode == nil) { _, closed in
            if closed {
                actions.resignDismissedFieldEditor(for: windowID)
                store.resumeAutoFollow()
                actions.focusActiveSession()
            } else {
                store.suppressAutoFollow()
            }
        }
        // a native picker owns keyboard focus like a palette: pair auto-follow suppression per window, then
        // return first responder to this window's terminal after every resolution path.
        .onChange(of: pick.modalPending) { old, new in
            if !old, new, !pickSuppressesAutoFollow {
                // a socket-driven picker may arrive with a title-bar popover already open; dismiss them
                // all so no second interactive surface remains above the modal picker. The quick-terminal
                // panel is now exactly that surface and the worst of them: it floats above every window and
                // holds key, so the picker would open under it with neither the screen nor the keyboard.
                // `canShow` stops the reverse order; this is the same class from the other direction.
                QuickTerminalController.shared.hide()
                recentSessionsShown = false
                attentionPopoverShown = false
                customCommandsShown = false
                store.suppressAutoFollow()
                pickSuppressesAutoFollow = true
            } else if old, !new, pickSuppressesAutoFollow {
                store.resumeAutoFollow()
                pickSuppressesAutoFollow = false
                if pickFocusRestoration.pickerResolved(isFrontmost: isFrontmost) {
                    restoreFocusAfterPick()
                }
            }
            if old, !new { HtmlOverlayRegistry.shared.retryPageCloses(in: store) }
        }
        // `GhosttyApp` isn't observable, so re-read every mirror when a settings appearance change posts.
        .onReceive(NotificationCenter.default.publisher(for: .agtermAppearanceChanged)) { _ in
            terminalColor = WindowContentView.resolvedTerminalColor()
            toolbarMode = WindowContentView.resolvedToolbarMode()
            chromeText = WindowContentView.resolvedChromeText()
            splitDividerColor = GhosttyApp.shared.splitDividerColor
            attentionButtonEnabled = WindowContentView.resolvedAttentionButtonEnabled()
            hiddenInterfaceElements = WindowContentView.resolvedHiddenInterfaceElements()
            inactivePaneMute = WindowContentView.resolvedInactivePaneMute()
            windowOpacity = WindowContentView.resolvedWindowOpacity()
            ignoreReduceTransparency = WindowContentView.resolvedIgnoreReduceTransparency()
            sidebarShift = WindowContentView.resolvedSidebarShift()
        }
        .modifier(FullscreenEdgeObserver { note in
            if let state = fullscreenState(from: note) { windowFullscreen = state }
        })
        // blend the title bar with the terminal; report frontmost/close to the library; surface the window
        // un-minimized on launch. a child view: it reads the OS title in its own body, never in this one.
        .background(windowTitleSync)
        .onAppear {
            terminalZoom.targetResolver = { [store] in
                TerminalZoomController.resolveTarget(store: store)
            }
            TerminalZoomRegistry.shared.register(windowID, controller: terminalZoom)
            registerDashboard()
            PickRegistry.shared.register(windowID, controller: pick)
        }
        .onDisappear {
            TerminalZoomRegistry.shared.unregister(windowID)
            tearDownDashboard()
            if pickSuppressesAutoFollow {
                store.resumeAutoFollow()
                pickSuppressesAutoFollow = false
            }
            PickRegistry.shared.unregister(windowID)
            store.workspaces.flatMap(\.sessions).forEach { $0.cancelPendingAsk() }
        }
    }

    private var openOverlaySessionIDs: [UUID] {
        store.workspaces.flatMap(\.sessions).compactMap { session in
            session.overlayActive ? session.id : nil
        }
    }

    private func handleClosedEditorOverlays(previousOpenOverlaySessionIDs old: [UUID],
                                            currentOpenOverlaySessionIDs new: [UUID]) {
        let closed = Set(old).subtracting(new)
        if let id = actions.keymapEditOverlaySession, closed.contains(id) {
            actions.keymapEditOverlaySession = nil
            actions.reloadKeymap()
        }
        if let id = actions.hooksEditOverlaySession, closed.contains(id) {
            actions.hooksEditOverlaySession = nil
            actions.reloadHooks()
        }
        if let id = actions.ghosttyEditOverlaySession, closed.contains(id) {
            // the reload is skipped when the file is unchanged, so a no-op editor session keeps its font zoom.
            actions.ghosttyEditOverlaySession = nil
            actions.reloadGhosttyConfigIfEdited()
        }
    }

    /// The separator between the custom titlebar row and the content below it, themed (`chromeText` at low
    /// opacity) so it stays visible on light themes. Both columns draw it so the line runs full width.
    /// Hidden mode draws nothing: `titlebarHeight` is 0 there, so with no row above it the line would sit
    /// on the window's top edge separating nothing, which reads as a rendering artifact (#368).
    @ViewBuilder private var titlebarHairline: some View {
        if toolbarMode != .hidden {
            Rectangle()
                .fill(chromeText.opacity(0.1))
                .frame(height: 1)
        }
    }

    /// A plain `HStack` (sidebar + themed draggable divider + terminal) instead of `NavigationSplitView`, so
    /// macOS 26 can't impose Liquid-Glass sidebar chrome (inset panel, toggle capsule) or the toolbar style.
    @ViewBuilder private var splitRoot: some View {
        HStack(spacing: 0) {
            if store.sidebarVisible {
                sidebarColumn
                    .frame(width: CGFloat(store.sidebarWidth))
                sidebarDivider
                    // the divider is the middle HStack child, so without this the detail column (drawn last)
                    // shadows the right half of the grab handle and only a few points stay grabbable.
                    .zIndex(1)
            }
            detailColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // DO NOT animate visibility: interpolating the detail column's frame reflows (set_size) and
        // force-repaints (refresh) EVERY eager-deck surface each display frame, hidden opacity-0 panes
        // included, and janks a many-session window. The mode switch is safe — it swaps sidebar CONTENT,
        // not the split width, so the detail column (and the deck) never resize.
        .animation(.easeInOut(duration: 0.15), value: store.sidebarMode)
    }

    /// Stays mounted behind every modal, zoom included, so frontmost-driven cleanup belongs here, not on
    /// `windowOverlayLayer` (absent while zoomed): else the old front window's palette survives the handoff.
    private var alwaysMountedSplitLayer: some View {
        splitRoot
            .padding(.top, titlebarHeight)
            .opacity(terminalZoom.target == nil ? 1 : 0)
            .allowsHitTesting(terminalZoom.target == nil)
            .onChange(of: isFrontmost) { _, frontmost in
                if frontmost, pick.modalPending { palette.close() }
                if frontmost, pickFocusRestoration.windowBecameFrontmost(pickPending: pick.modalPending) {
                    restoreFocusAfterPick()
                }
            }
    }

    private var sidebarColumn: some View {
        VStack(spacing: 0) {
            titlebarHairline
            WorkspaceSidebar(store: store, actions: actions)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if let panel = store.sidebarPanel, !store.sidebarPanelReleased {
                    SidebarPanelView(store: store, panel: panel,
                                     room: sidebarColumnHeight - sidebarFooterHeight - SidebarPanel.minListHeight, tint: chromeText,
                                     toolTipsShown: sidebarToolTipsShown)
                }
                bottomBar
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarFooterHeight = $0 }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarColumnHeight = $0 }
        // sits behind the transparent outline + bottom bar so the column reads as one surface, behind the
        // content (never tints row text) and over the window background (composes with translucency/blur).
        .background(sidebarTintWash)
    }

    /// The wash for the current `sidebarShift`: black (darker) or white (lighter) at the shift's magnitude
    /// over the window background — equivalent to blending the terminal color toward black/white, and the
    /// same over an opaque or a translucent+blurred backdrop. Neutral (`amount == 0`) renders nothing.
    @ViewBuilder private var sidebarTintWash: some View {
        let amount = AppSettings.sidebarShiftAmount(strength: sidebarShift)
        if amount != 0 {
            Color(white: amount > 0 ? 0 : 1).opacity(abs(amount))
        }
    }

    /// A 1px themed vertical separator with a wider invisible drag handle to resize the sidebar.
    private var sidebarDivider: some View {
        Rectangle()
            .fill(chromeText.opacity(0.1))
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 12)
                    .background(SidebarHandle())
                    .contentShape(Rectangle())
                    // per MOVE, not just on entry: the handle overhangs the terminal, whose surface re-asserts
                    // its own shape on every move, and one set on entry cannot hold against it (issue #324).
                    .onContinuousHover { phase in
                        switch phase {
                        case .active:
                            dividerHovered = true
                            setDividerCursor()
                        case .ended:
                            dividerHovered = false
                            // a drag past the width clamp leaves the handle under the pointer; the drag's own
                            // re-assert owns the cursor until release.
                            if !dividerDragging { NSCursor.arrow.set() }
                        }
                    }
                    .gesture(
                        // width comes from the absolute cursor X, NOT accumulated translation: the divider
                        // moves with the width, so translation feeds back on itself and the line flickers.
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                dividerDragging = true
                                store.sidebarWidth = AppStore.clampSidebarWidth(Double(value.location.x))
                                // past the clamp the divider stops following the pointer, which ends up over
                                // live terminal with no hover event left to repaint ↔.
                                setDividerCursor()
                            }
                            // persist the new width once, on release, not on every drag tick.
                            .onEnded { _ in
                                dividerDragging = false
                                if !dividerHovered { NSCursor.arrow.set() }
                                store.save()
                            }
                    )
            }
    }

    /// Paint ↔ for the sidebar handle, then once more on the next runloop turn: a cursor replacement still
    /// lands after this synchronous `.set()` returns — SwiftUI hosts the terminal surface and resets the
    /// cursor as the mouse moves (see `GhosttySurfaceView.cursorUpdate`) — so a single set loses the race.
    /// The deferred pass re-reads `dividerHovered` rather than capturing it, so a re-assert arriving after
    /// the pointer left cannot strand ↔ over live terminal text.
    private func setDividerCursor() {
        NSCursor.resizeLeftRight.set()
        DispatchQueue.main.async {
            guard dividerHovered || dividerDragging else { return }
            NSCursor.resizeLeftRight.set()
        }
    }

    @ViewBuilder private var detailColumn: some View {
        VStack(spacing: 0) {
            titlebarHairline
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // with the title bar hidden the top rows lie in the window server's drag region, where a drag moves
                // the window instead of selecting text; see `WindowControlArea`
                .background { Color.clear.contentShape(Rectangle()) }
                // the overlay renders in-deck inside `sessionDetail` (`overlayPanel`), not at this level.
                .overlay(alignment: .topTrailing) { searchBarLayer }
                // over the terminals, not above them: a row would resize every pane on each connection change
                .overlay(alignment: .top) { remoteConnectionLayer }
        }
    }

    @ViewBuilder private var remoteConnectionLayer: some View {
        // zoom hides the deck by opacity alone, which would leave the notices covering the zoomed pane
        if terminalZoom.target == nil, let state = store.catalogState,
           let host = library.windows.first(where: { $0.id == windowID })?.source?.host {
            VStack(spacing: 6) {
                if store.catalogPaused, !state.isRefused {
                    RemoteConnectionStrip(notice: RemoteCatalogMirror.pausedNotice(host: host), symbol: "exclamationmark.icloud",
                                          action: ("Retry", { actions.retryRemoteWindow(windowID) }),
                                          chromeText: chromeText, terminalColor: terminalColor)
                } else if let notice = state.windowNotice(host: host) {
                    RemoteConnectionStrip(notice: notice, symbol: state.isRefused ? "exclamationmark.icloud" : "icloud.slash",
                                          chromeText: chromeText, terminalColor: terminalColor)
                }
                if let remote = store.remoteActions, remote.unknownCount > 0 {
                    RemoteConnectionStrip(notice: "\(remote.unknownCount) action\(remote.unknownCount == 1 ? "" : "s") on \(host) "
                                              + "with an unknown outcome",
                                          symbol: "questionmark.circle", action: ("Dismiss", { remote.dismissUnknown() }),
                                          identifier: "remote-unknown", chromeText: chromeText, terminalColor: terminalColor)
                }
            }
            .padding(.top, 8)
            .padding(.horizontal, 8)
        }
    }

    /// A top-aligned `.overlay` on `detailPane` — NOT inside any session's `sessionDetail`/HSplitView ZStack,
    /// so toggling it can't perturb the split and overrun the NSSplitView into the titlebar. Shown while zoom
    /// is off and the active session's `searchActive` is set, and out of the way of a page or program covering the
    /// searched pane, whose own Find takes that corner. It sits at the top right of the searched pane, so it never
    /// covers the other pane's page; the pane frames are the ones the deck publishes for HUDs.
    /// The frames are not observed, so a divider drag moves the bar at the next redraw.
    @ViewBuilder private var searchBarLayer: some View {
        if terminalZoom.target == nil, let session = store.activeSession, session.searchActive, !session.searchSurfaceCovered {
            TerminalSearchBar(
                needle: Binding(
                    get: { session.searchNeedle },
                    // updateSearchNeedle is the single writer of the active session's searchNeedle.
                    set: { actions.updateSearchNeedle($0) }
                ),
                displayText: session.searchDisplayText,
                onNext: { actions.navigateSearch(.next) },
                onPrevious: { actions.navigateSearch(.previous) },
                onClose: { actions.endSearch() },
                chromeText: chromeText,
                terminalColor: terminalColor,
                toolTipsShown: !chromeCovered,
                takesFocus: !(isFrontmost && palette.mode != nil)
            )
            .background(HudClickCover())
            .padding(.top, 8 + (searchPaneInsets(session)?.top ?? 0))
            .padding(.trailing, 8 + (searchPaneInsets(session)?.trailing ?? 0))
        }
    }

    // how far the searched pane's top-right corner sits from the session detail's, nil to use the detail's own corner
    private func searchPaneInsets(_ session: Session) -> (top: CGFloat, trailing: CGFloat)? {
        guard let pane = session.searchPane, session.rendersPane(pane), let frame = session.hudPaneFrames[pane].map(CGRect.init),
              let detail = session.hudPaneFrames.detail else { return nil }
        return (frame.minY, max(0, CGFloat(detail.width) - frame.maxX))
    }

    /// Keeps the primary host stable through lazy surface creation, but remounts it when one live surface
    /// replaces another (split-survivor promotion): `updateNSView` cannot replace the view `makeNSView`
    /// returned, so session identity alone would keep hosting the torn-down prior primary.
    func primarySurfaceID(_ session: Session) -> String {
        // the revision is not observed, and a fresh attach bumps it with nothing else changing
        _ = ZmxLeadBook.shared.attachments
        // the pane identity remounts the host when a split with no surface is promoted: the slot goes nil, which
        // bumps no revision, and the host would keep the torn-down primary
        return "\(session.id.uuidString)-primary-\(session.paneIdentity.uuidString)-\(session.primarySurfaceHostRevision)-\(session.primaryRespawns)"
    }

    /// Opacity of the mute wash, shared by the inactive split pane and the backdrop behind a floating panel
    /// (overlay, quick terminal). 0 = the user turned muting off.
    ///
    /// Scaled by the opacity the window actually renders at, because the wash color is opaque while a
    /// translucent backing is not: painting alpha `m` over backing alpha `p` leaves the body at `m + p(1-m)`
    /// against a title bar still at `p`. Nothing removes that difference — coverage only adds — so the scale
    /// shrinks it in step with the window's own transparency and is a no-op at full opacity.
    var muteWashOpacity: Double {
        AppSettings.muteOpacity(strength: inactivePaneMute) * effectiveWindowOpacity
    }

    /// The saved opacity, except where `WindowAppearance.sync` forces the window opaque without touching
    /// that setting. There body and title bar share one opaque backing, so the wash needs no scaling and
    /// scaling it would under-mute — down to nothing at a saved opacity of 0.
    private var effectiveWindowOpacity: Double {
        let forcedOpaque = windowFullscreen
            || AppSettings.windowReducesTransparency(system: reduceTransparency, ignoring: ignoreReduceTransparency)
        return forcedOpaque ? 1 : windowOpacity
    }

    /// washColor blends background→background so the wash fades only text: the pane's solid color, else
    /// the theme. Unobserved, so a background set under a painted wash shows at the next observed change.
    func washColor(hex: String?) -> Color {
        guard let nsColor = NSColor(agtermHex: hex) else { return terminalColor }
        return Color(nsColor: nsColor)
    }

    /// This window's live fullscreen state from a fullscreen notification, nil when another window posted it.
    private func fullscreenState(from note: Notification) -> Bool? {
        guard let window = note.object as? NSWindow,
              WindowRegistry.shared.windowID(for: window) == windowID else { return nil }
        return window.styleMask.contains(.fullScreen)
    }

    /// The terminal background color from the ghostty config, with a dark fallback if libghostty has none.
    /// Not private: the quick-terminal panel paints the same backing, its surface drawing transparent under
    /// `background-opacity = 0` exactly as a window's does.
    static func resolvedTerminalColor() -> Color {
        Color(nsColor: GhosttyApp.shared.terminalBackgroundColor
            ?? NSColor(srgbRed: 0.157, green: 0.173, blue: 0.204, alpha: 1))
    }

    private static func resolvedToolbarMode() -> ToolbarMode {
        GhosttyApp.shared.toolbarMode
    }

    private static func resolvedAttentionButtonEnabled() -> Bool {
        GhosttyApp.shared.attentionButtonEnabled
    }

    private static func resolvedHiddenInterfaceElements() -> Set<InterfaceElement> {
        GhosttyApp.shared.hiddenInterfaceElements
    }

    /// Whether a title-bar / sidebar-footer chrome element should be drawn, per Settings ▸ Interface and
    /// each element's `hiddenByDefault`.
    func shows(_ element: InterfaceElement) -> Bool {
        !hiddenInterfaceElements.contains(element)
    }

    private static func resolvedInactivePaneMute() -> Int {
        GhosttyApp.shared.inactivePaneMuteStrength
    }

    private static func resolvedWindowOpacity() -> Double {
        GhosttyApp.shared.windowOpacity
    }

    private static func resolvedIgnoreReduceTransparency() -> Bool {
        GhosttyApp.shared.ignoreReduceTransparency
    }

    private static func resolvedSidebarShift() -> Int {
        GhosttyApp.shared.sidebarBackgroundShift
    }

    /// The terminal theme's foreground color, with a light fallback if libghostty hasn't reported one.
    static func resolvedChromeText() -> Color {
        Color(nsColor: GhosttyApp.shared.terminalForegroundColor ?? .labelColor)
    }

    /// The base text with the action's current shortcut appended (`Toggle Sidebar (⌃⌘S)`), or bare when it
    /// has none — via the SAME `AppActions.shortcutGlyph` the palette uses, so a rebind shows the new chord.
    /// Non-private so the `+RecentSessions` attention button can build its tooltip.
    func helpHint(_ base: String, _ action: Action) -> String {
        guard let glyph = actions.shortcutGlyph(for: action) else { return base }
        return "\(base) (\(glyph))"
    }

    /// The window-level overlays (palettes, Ctrl-Tab switcher) as one ZStack sibling INSIDE
    /// the body's root ZStack, not body-level `.overlay`s, so it can be inset below the titlebar and ordered
    /// BELOW `customTitlebar`. Every child is conditional, so an empty layer is not hit-testable and the
    /// terminal below stays interactive. Order here = z-order (switcher over palette). The quick terminal is
    /// NOT here — it is a detached panel, above every window rather than inside one.
    private var windowOverlayLayer: some View {
        ZStack {
            commandPaletteOverlay
            sessionSwitcherOverlay
            // opening the dashboard closes the three above, so ordering only settles the empty case.
            dashboardOverlay
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// True only for the frontmost window: the palette and switcher are app-global singles on the frontmost
    /// store, so only that window mounts their overlays — else every open window renders a duplicate,
    /// contending for focus and showing the wrong window's candidates. `activeWindowID`
    /// (frontmost-or-first-open) matches exactly one window even before the first `didBecomeKey` sets
    /// `frontmostWindowID`, and is observed, so this reacts.
    private var isFrontmost: Bool { library.activeWindowID == windowID }

    /// Where the terminal area starts ON SCREEN: the sidebar column plus its 1pt divider, or 0 whenever no
    /// sidebar is showing. The palette and switcher center their panel over THAT area rather than the whole
    /// window, which otherwise reads as off-center whenever the sidebar is up. The palette's scrim stays
    /// full width and dismisses on a click anywhere; the switcher's is deliberately click-through and ends
    /// on Ctrl release.
    ///
    /// Zoom and the dashboard are why `store.sidebarVisible` alone is not the answer: both leave that flag
    /// set while covering the sidebar (zoom drops `alwaysMountedSplitLayer` to opacity 0, the dashboard
    /// paints over it), and `pickPaletteOverlay` is mounted through both. Reading the flag there shifts a
    /// picker by half a sidebar that is not on screen.
    private var terminalAreaInset: Double {
        guard store.sidebarVisible, terminalZoom.target == nil, !dashboard.isOpen else { return 0 }
        return store.sidebarWidth + 1
    }

    /// Mounted only while a palette is open in the frontmost window; its content (search field + result
    /// list) is rebuilt from `palette.mode`.
    @ViewBuilder private var commandPaletteOverlay: some View {
        if isFrontmost, !pick.modalPending, palette.mode != nil {
            CommandPalette(controller: palette, actions: actions, terminalAreaInset: terminalAreaInset)
        }
    }

    /// Per-window rather than frontmost-global, so a caller can present one in a background window without
    /// duplicating it elsewhere. Selection reports the caller's original item index even though fuzzy
    /// filtering reorders the visible rows. Keyed by the pending id so a picker replacing another in the same
    /// view update gets fresh palette state, not the previous picker's rows and their captured items.
    @ViewBuilder private var pickPaletteOverlay: some View {
        if let pending = pick.pending {
            CommandPalette(
                controller: palette,
                actions: actions,
                terminalAreaInset: terminalAreaInset,
                items: pending.items.enumerated().map { index, item in
                    let indicator = item.indicator
                    return PaletteItem(id: item.id, title: item.label, subtitle: item.subtitle, search: item.search,
                                       indicator: { indicator },
                                       run: {
                        pick.resolve(ControlPickResult(
                            result: .picked,
                            id: item.id,
                            label: item.label,
                            index: index
                        ))
                    })
                },
                prompt: pending.prompt,
                initialQuery: pending.query,
                initialSelection: pending.selection,
                allowCustom: pending.allowCustom,
                onCustom: { query in
                    pick.resolve(ControlPickResult(result: .custom, query: query))
                },
                onDismiss: {
                    // resolving a row can mount a queued pick in the slot before the palette dismisses
                    guard pick.pending?.id == pending.id else { return }
                    pick.cancel()
                }
            )
            .id(pending.id)
        }
    }

    private func askDialogOverlay(_ anchors: AskAnchorPreferences) -> some View {
        GeometryReader { proxy in
            if let ask = pick.pendingAsk {
                let valid = askAnchorIsValid(ask.anchor)
                ZStack {
                    Color.clear.contentShape(Rectangle()).onTapGesture {}
                    if let frame = askAnchorFrame(ask.anchor, anchors: anchors, proxy: proxy), valid {
                        AskDialogView(ask: ask, anchorFrame: frame, font: askFont,
                                      foreground: chromeText, background: terminalColor, focusAllowed: isFrontmost,
                                      draft: pick.askDraft, updateDraft: { pick.updateAskDraft(id: ask.id, $0) },
                                      onAnswer: { pick.answerAsk(id: ask.id, buttonAt: $0) },
                                      onDismiss: {
                                          guard pick.pendingAsk?.id == ask.id else { return }
                                          actions.escapePendingAsk(for: windowID)
                                      })
                    }
                }
                .id(ask.id)
                .onChange(of: valid, initial: true) { _, valid in
                    if !valid, pick.pendingAsk?.id == ask.id { pick.cancelAsk() }
                }
            }
        }
    }

    var askFont: NSFont {
        let size = actions.settingsModel?.settings.fontSize ?? GhosttyApp.shared.baseFontSize
        if let family = actions.settingsModel?.settings.fontFamily, let font = NSFont(name: family, size: size) {
            return font
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private func askAnchorIsValid(_ anchor: AskAnchor?) -> Bool {
        guard let anchor else { return true }
        guard store.selectedSessionID == anchor.sessionID,
              let session = store.session(withID: anchor.sessionID) else { return false }
        guard let identity = anchor.paneIdentity else { return anchor.pane == nil }
        guard let pane = session.paneRole(forIdentity: identity) else { return false }
        return session.rendersPane(pane)
    }

    private func askAnchorFrame(_ anchor: AskAnchor?, anchors: AskAnchorPreferences, proxy: GeometryProxy) -> CGRect? {
        guard let anchor else {
            return CGRect(x: terminalAreaInset, y: titlebarHeight, width: max(0, proxy.size.width - terminalAreaInset),
                          height: max(0, proxy.size.height - titlebarHeight))
        }
        guard anchors.sessionID == anchor.sessionID else { return nil }
        if let identity = anchor.paneIdentity {
            guard let session = store.session(withID: anchor.sessionID),
                  let pane = session.paneRole(forIdentity: identity), let bounds = anchors.panes[pane] else { return nil }
            return proxy[bounds]
        }
        return anchors.container.map { proxy[$0] }
    }

    /// The Ctrl-Tab session switcher overlay, mounted only while cycling in the frontmost window.
    @ViewBuilder private var sessionSwitcherOverlay: some View {
        if isFrontmost, sessionSwitcher.isActive {
            SessionSwitcherOverlay(switcher: sessionSwitcher, store: store, terminalAreaInset: terminalAreaInset)
        }
    }

    /// Whether a window modal (a palette, the switcher, a pick or an ask) is drawn over the sidebar and the
    /// deck, which AppKit tooltips cannot see, so chrome there gates its tooltips on it.
    var chromeCovered: Bool {
        // zoom draws neither the palette nor the switcher, and one opened in another window stays set
        let paletteDrawn = isFrontmost && terminalZoom.target == nil && (palette.mode != nil || sessionSwitcher.isActive)
        return pick.modalPending || paletteDrawn
    }

    private var sidebarToolTipsShown: Bool {
        terminalZoom.target == nil && !dashboard.isOpen && !chromeCovered
    }

    /// The sidebar footer, source-list style: two add controls on the left (a workspace; a menu adding a
    /// session at the default cwd or a picked directory) and two view toggles on the right (the workspace
    /// focus filter, the flagged working-set view). Each is hideable via Settings ▸ Interface (`shows(_:)`).
    private var bottomBar: some View {
        let tipsShown = sidebarToolTipsShown
        return HStack(spacing: 2) {
            if shows(.newWorkspace) {
                Button {
                    actions.newWorkspace()
                } label: {
                    Image(systemName: InterfaceElement.newWorkspace.symbolName!)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(store.serverActionsBlocked)
                .toolTip(helpHint("New Workspace", .newWorkspace), isShown: tipsShown)
                .accessibilityLabel("New Workspace")
            }

            if shows(.newSession) {
                FooterAddSessionButton(tint: NSColor(chromeText), openDirectoryEnabled: !store.isRemoteWindow,
                                       newSession: { actions.newSession() }, openDirectory: { actions.openDirectory() })
                    .frame(width: 24, height: 22)
                    .disabled(store.serverActionsBlocked)
                    .toolTip(helpHint("New Session", .newSession), isShown: tipsShown)
            }

            Spacer()

            // apply or suspend the marked-workspace filter WITHOUT losing the set, so peeking at the whole
            // tree costs one click each way. 2-state glyph (filled while applied): indicator and control.
            if shows(.focusFilter) {
                Button {
                    actions.toggleFocusFilter()
                } label: {
                    Image(systemName: store.focusEnabled ? "square.grid.2x2.fill" : InterfaceElement.focusFilter.symbolName!)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                // nothing marked = nothing to filter to, and the store refuses an empty set anyway. The
                // explicit chromeText foregroundStyle defeats SwiftUI's disabled dimming, so mute by hand.
                .disabled(store.focusedWorkspaceIDs.isEmpty)
                .opacity(store.focusedWorkspaceIDs.isEmpty ? 0.35 : 1)
                .toolTip(helpHint(store.focusEnabled ? "Show all workspaces" : "Show only focused workspaces",
                                  .toggleWorkspaceFilter), isShown: tipsShown)
                .accessibilityLabel("Toggle Workspace Filter")
                // the only accessibility-observable read of the filter state.
                .accessibilityValue(store.focusEnabled ? "on" : "off")
                .accessibilityIdentifier("focus-filter-toggle")
            }

            // flip the sidebar between the workspace tree and the flagged working-set view. 2-state
            // glyph (filled in flagged mode); the switch animates via splitRoot's `.animation(value:)`.
            if shows(.flaggedView) {
                Button {
                    actions.toggleFlaggedView()
                } label: {
                    let flagged = store.sidebarMode == .flagged
                    Image(systemName: flagged ? "flag.fill" : InterfaceElement.flaggedView.symbolName!)
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                // disable entering an empty flagged view (tree mode + no flags); stays enabled in flagged
                // mode and a projection so the button can always switch back to the tree. Hand-muted, like the filter above.
                .disabled(store.showsOrdinaryTree && store.flaggedSessions.isEmpty)
                .opacity(store.showsOrdinaryTree && store.flaggedSessions.isEmpty ? 0.35 : 1)
                .toolTip(helpHint(store.showsOrdinaryTree ? "Show flagged sessions" : "Show all sessions", .toggleFlaggedView),
                         isShown: tipsShown)
                .accessibilityLabel("Toggle Flagged View")
                .accessibilityIdentifier("flagged-view-toggle")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        // the add buttons track the terminal theme's foreground, matching the sidebar rows above.
        .foregroundStyle(chromeText)
        // no explicit background: the sidebar is transparent (the window's terminal color shows through),
        // so a `.bar` material here would paint a mismatched darker strip.
    }

}

/// Both native-fullscreen edges as ONE modifier on `WindowContentView`'s root chain: that body is at the
/// type checker's limit and two more `onReceive`s there fail to compile in reasonable time. The handler
/// reads the live style mask, so one closure serves both edges.
private struct FullscreenEdgeObserver: ViewModifier {
    let onEdge: (Notification) -> Void

    func body(content: Content) -> some View {
        let center = NotificationCenter.default
        return content
            .onReceive(center.publisher(for: NSWindow.didEnterFullScreenNotification), perform: onEdge)
            .onReceive(center.publisher(for: NSWindow.didExitFullScreenNotification), perform: onEdge)
    }
}
