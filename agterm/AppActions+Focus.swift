import agtermCore
import AppKit
import SwiftUI

/// Session/pane focus mechanics split out of the main `AppActions` declaration: moving first responder into
/// the active session or a split pane, revealing a blocked or notification-clicked session's waiting pane,
/// and the modal guards (terminal zoom, dashboard overlay) that keep those moves off a hidden surface.
extension AppActions {
    // MARK: - Notification bridges

    /// Bridge for `.agtermAutoFollowed`: an idle auto-follow moved some window's selection to a blocked
    /// session. Selection alone does NOT move first responder (the eager deck keeps the prior surface), so
    /// pull focus in, but ONLY when the firing window is key — a non-key window keeps just the selection and
    /// focuses when it next becomes key, which is also what makes `revealActiveBlockedPane`'s frontmost (=
    /// key) store the firing window. It reveals the pane that set the status (split/scratch), so the jump
    /// lands on the waiting pane, not the plain focused one.
    func autoFollowed(_ sessionID: UUID?, indicator: AgentIndicator?) {
        guard let sessionID, let windowID = library.windowID(forSession: sessionID),
              WindowRegistry.shared.isKeyWindow(windowID) else { return }
        // never reveal behind the zoom layer: the reveal mutates scratch visibility / splitFocused, exactly
        // the hidden-state writes zoom forbids. the auto-follow SELECTION stands (the user lands on the
        // blocked session when they exit zoom); only the pane reveal is skipped.
        guard TerminalZoomRegistry.shared.controller(for: windowID)?.target == nil else { return }
        revealActiveBlockedPane(captured: indicator)
    }

    // MARK: - Modal focus guards

    /// Resigns a dismissed field editor before handing focus to the terminal or ask.
    func resignDismissedFieldEditor(for windowID: UUID?) {
        guard let windowID, library.activeWindowID == windowID, !renamePending, palette?.mode == nil,
              PickRegistry.shared.controller(for: windowID)?.modalPending != true,
              let window = NSApp.windows.first(where: { WindowRegistry.shared.windowID(for: $0) == windowID }),
              KeyboardMonitor.editsText(window.firstResponder) else { return }
        if let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField,
           (field.delegate as? SidebarRenameController)?.isEditing == true { return }
        let catchers = AskKeyCatcher.KeyCatcherView.sessionCatchers.objectEnumerator()?.allObjects as? [AskKeyCatcher.KeyCatcherView]
        if catchers?.contains(where: { $0.holds(window.firstResponder) }) == true { return }
        window.makeFirstResponder(nil)
    }

    /// Whether the frontmost window's dashboard grid overlay is open. Like a zoom or an open palette it is
    /// modal and its key-catcher owns first responder, so `focusActiveSession` must not grab the active
    /// session's surface while it is up (that surface is a view-only grid cell).
    private var dashboardActive: Bool {
        DashboardControllerRegistry.shared.controller(for: library.activeWindowID)?.isOpen == true
    }

    /// Checks the window slot for a pick or GUI ask; terminal asks are checked through `deferFocusToAsk`.
    func pickActive(for windowID: WindowInfo.ID?) -> Bool {
        PickRegistry.shared.controller(for: windowID)?.modalPending == true
    }

    @discardableResult
    func escapePendingAsk(for windowID: WindowInfo.ID?) -> Bool {
        guard let controller = PickRegistry.shared.controller(for: windowID),
              controller.pendingAsk != nil else { return false }
        let window = NSApp.windows.first { WindowRegistry.shared.windowID(for: $0) == windowID }
        if let responder = window?.firstResponder, AskEditorBox.isAskEditor(responder), composing(responder) { return true }
        controller.escapeAsk()
        return true
    }

    /// Dismisses only the session dialog currently eligible to receive keys. A dialog whose editor is mid
    /// composition keeps the chord without closing, so the close ladder never reaches the session behind it.
    func escapePendingSessionAsk() -> Bool {
        guard let session = store?.activeSession, let ask = session.askPending,
              let catcher = AskKeyCatcher.KeyCatcherView.sessionCatchers.object(forKey: session.id as NSUUID),
              catcher.canFocus else { return false }
        if let responder = catcher.window?.firstResponder, catcher.holds(responder), composing(responder) { return true }
        return session.resolveAsk(id: ask.id, ControlAskResult(result: .escaped))
    }

    private func composing(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.hasMarkedText() == true
    }

    /// Whether terminal zoom is active in the window OWNING this session — the right gate for the
    /// session-addressed focus paths, since control commands resolve sessions across ALL windows: gating on
    /// the FRONTMOST window's zoom would silently drop the focus step for an un-zoomed background window,
    /// and miss a zoomed non-frontmost one.
    private func terminalZoomActive(for session: Session) -> Bool {
        zoomTarget(for: session) != nil
    }

    /// Whether the dashboard overlay is open in the window OWNING this session — the session-scoped twin of
    /// the frontmost `dashboardActive`, window-scoped for the same cross-window reason as
    /// `terminalZoomActive(for:)` (`focusSplitPane`'s callers can target ANY window). Unlike the frontmost
    /// case's grid cell, a NON-member deck surface behind the modal is NOT view-only, so grabbing first
    /// responder for it would steal keystrokes into a hidden terminal.
    private func dashboardActive(for session: Session) -> Bool {
        guard let windowID = library.windowID(forSession: session.id) else { return false }
        return DashboardControllerRegistry.shared.controller(for: windowID)?.isOpen == true
    }

    /// Whether `session` is selected in its OWN window. The deck mounts every session and only hides the
    /// unselected ones, so their surfaces still accept first responder and focusing one types into a
    /// terminal the user cannot see. Control reaches here on background targets; GUI callers select first.
    /// Unresolvable ownership does not block, like the window-scoped gates below.
    func sessionIsSelected(_ session: Session) -> Bool {
        guard let owner = library.store(forSession: session.id) else { return true }
        return owner.selectedSessionID == session.id
    }

    // MARK: - Reveal & focus

    /// Reveal and focus the active session's blocked pane, reading its agent-status pane tag so navigation
    /// lands on the pane actually waiting for input, not the plain focused pane. Called on every user-initiated
    /// selection — auto-follow, attention nav (⌃⌥↑/↓), session nav (⌥⌘↑/↓/first/last), the ⌃P/attention
    /// palettes, a sidebar row click, a title-bar bell popover row, a Dock-menu session row — and a no-op
    /// (plain `focusActiveSession`) for an idle or active session, so ordinary selections and a working agent's
    /// informational pane tag never move the pane selection. `.right` with a split goes through `focusSplitPane`, a FIXED
    /// target, NOT the `splitFocused`-following `focusActiveSession`: a SHOWN split's deck re-render churns first
    /// responder onto the main pane, whose `onFocusChange` writes `splitFocused = false`, so a follow-the-flag
    /// target chases the wrong pane while re-asserting the split surface wins the race (its `onFocusChange`
    /// re-sets true).
    /// `.scratch` shows the scratch only when hidden (never a bare toggle, which could HIDE a shown one) so
    /// `topmostSurface` resolves to it; `.left`/nil clear `splitFocused` and target the primary even when the
    /// right pane held focus before selection, the retry loops covering a surface materializing a beat later.
    /// Inversely, a NON-scratch target with the scratch SHOWN hides it (keep-alive `toggleScratch`) FIRST, or
    /// both focus paths resolve to it as `topmostSurface` and nav never reaches the blocked pane; only the
    /// scratch cover is dismissed — closing a running overlay would kill its program. Callers pass the
    /// indicator from `AppStore.selectSession`/`navigateSession`, captured before either clears an `autoReset`
    /// status.
    /// A plain visit passes `keepingChosenPane`, so a status the user already hid behind the other pane does not
    /// swap a hidden split back on every return; attention nav, attention lists and auto-follow always reveal.
    func revealActiveBlockedPane(captured indicator: AgentIndicator?, keepingChosenPane: Bool = false) {
        guard let indicator else { focusActiveSession(); return }
        guard let store, let session = store.activeSession else { focusActiveSession(); return }
        // a no-op unless the status needs attention: the scratch-hide / split-focus side effects must never
        // fire on plain navigation to a still-active session, or one merely showing its keep-alive scratch.
        guard indicator.status.needsAttention else { focusActiveSession(); return }
        // a mirrored status for a pane with no counterpart here names no pane to reveal
        guard session.remotePresentation?.statusOwnerUnknown != true else { focusActiveSession(); return }
        let pane = indicator.statusPane
        // ahead of the scratch: with nothing to reveal, whatever covers the chosen pane stays
        if keepingChosenPane, pane != .scratch, session.keepsChosenPane, (pane == .right) != session.splitFocused {
            focusActiveSession()
            return
        }
        // a shown scratch masks a non-scratch block; overlays are deliberately left alone.
        if pane != .scratch, session.scratchActive { setScratchShown(false, of: session, in: store) }
        switch pane {
        case .right where session.hasSplit:
            session.splitFocused = true
            focusSplitPane(session, wantSplit: true)
        case .scratch:
            if !session.scratchActive { setScratchShown(true, of: session, in: store) }
            focusActiveSession()
        case .left, .right, .none:
            session.splitFocused = false
            focusSplitPane(session, wantSplit: false)
        }
    }

    /// Whether an attention row can be acted on right now: its window open and not under a cover, its
    /// session still there. Asked at render and again at the pick, since a row outlives all three.
    func canSelectAttention(windowID: WindowInfo.ID, sessionID: UUID) -> Bool {
        uiActionsEnabled(for: windowID) && library.store(for: windowID)?.session(withID: sessionID) != nil
    }

    /// Select a row of the cross-window attention list and reveal its pane, raising its window first when it
    /// is not the active one so `store` resolves there. A raise that fails (the window still attaching)
    /// drops the pick as a window step does.
    func selectAttention(windowID: WindowInfo.ID, sessionID: UUID, keepingChosenPane: Bool = false) {
        raiseAndSelect(windowID: windowID, sessionID: sessionID) {
            revealActiveBlockedPane(captured: $0, keepingChosenPane: keepingChosenPane)
        }
    }

    /// followSessionLink selects in the clicked pane's namespace and focuses without revealing a pane.
    func followSessionLink(_ id: UUID, from origin: LinkPolicy.ClickOrigin, pane: UUID?) {
        guard let target = library.sessionLinkTarget(id, from: origin, pane: pane) else { return }
        raiseAndSelect(windowID: target.windowID, sessionID: target.sessionID) { _ in focusActiveSession() }
    }

    /// openSessionLink selects a session link another app opened, by this instance's row id. Returns false while
    /// the row or its window is still loading, so the delegate retries; a refused link is settled.
    func openSessionLink(_ id: UUID) -> Bool {
        let owners = library.openIDs().filter { library.store(for: $0)?.session(withID: id) != nil }
        guard owners.count < 2 else { return true }
        guard let windowID = owners.first, WindowRegistry.shared.isRegistered(windowID) else { return false }
        guard canSelectAttention(windowID: windowID, sessionID: id) else { return true }
        NSApp.activate()
        // raiseAndSelect skips the raise for the active window, which an outside click can find minimized
        guard WindowRegistry.shared.raise(windowID) else { return false }
        takeFrontmost(windowID)
        raiseAndSelect(windowID: windowID, sessionID: id) { _ in focusActiveSession() }
        return true
    }

    private func raiseAndSelect(windowID: WindowInfo.ID, sessionID: UUID, focus: (AgentIndicator?) -> Void) {
        guard canSelectAttention(windowID: windowID, sessionID: sessionID),
              let target = library.store(for: windowID) else { return }
        if windowID != library.activeWindowID {
            guard WindowRegistry.shared.raise(windowID) else { return }
            takeFrontmost(windowID)
        }
        target.noteUserActivity()
        let indicator = target.openSession(sessionID)
        focus(indicator)
    }

    /// revealRestoredWindow fronts the window a recent-closed reopen restored into. It publishes the id
    /// itself, since `focusActiveSession` would outrun the key-window report.
    func revealRestoredWindow(_ id: WindowInfo.ID) {
        takeFrontmost(id)
        _ = WindowRegistry.shared.raise(id)
        focusActiveSession()
    }

    /// Move first responder back to the active session's topmost surface (after the quick terminal or a
    /// palette/rename field closes). Targets `topmostSurface` (overlay > scratch > active pane), so a close
    /// re-focuses whatever is actually visible and never a pane hidden under a cover, and re-asserts briefly
    /// since the target view may not be on-window yet. Bails only for the quick terminal: a window-level
    /// cover that owns focus and re-focuses the session on its own hide.
    func focusActiveSession(attempt: Int = 0, generation: Int? = nil) {
        let gen = generation ?? activeFocusGeneration
        guard gen == activeFocusGeneration else { return }
        if terminalZoomActive { return }
        if dashboardActive { return }
        if renamePending { return }
        // never grab terminal focus while a palette is open — it owns the keyboard. this also kills the retry
        // loop the instant a palette (re)opens, so the "Select Theme…" launcher (which closes the action
        // palette, then opens the .themes picker a tick later) keeps its field focus.
        if palette?.mode != nil { return }
        if pickActive(for: library.activeWindowID) { return }
        if quickTerminal.holdsKey { return }
        let pageCovers = store?.activeSession.map { HtmlOverlayRegistry.shared.focusCover(of: $0) } ?? false
        if !pageCovers, let view = store?.activeSession?.topmostSurface as? GhosttySurfaceView, let window = view.window {
            guard !view.deferFocusToAsk() else { return }
            window.makeFirstResponder(view)
        }
        guard attempt < 12 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.focusActiveSession(attempt: attempt + 1, generation: gen)
        }
    }

    /// focusRequestedSplit focuses a split asked for from another Mac. It arrives a round trip after the request, so a
    /// text field opened since, such as Find or a note in a review, keeps the keyboard.
    func focusRequestedSplit(_ session: Session) {
        let responder = window(of: session)?.firstResponder, typing = KeyboardMonitor.editsText(responder)
        let covered = session.coverOverlayVisible || session.scratchActive
        // a remote window can show the split before this call, which then finds the page being built again
        let returning = responder is NSWindow && !covered ? keyboardReturns[session.id]?.typedPage : nil
        for pane in OverlayPane.allCases where session.paneOverlayVisible(pane) {
            guard let id = session.paneOverlay(pane)?.html?.id, let page = HtmlOverlayRegistry.shared.existing(id),
                  id == returning || (page.holdsFocus && (typing || page.reviewed?.isWriting == true)) else { continue }
            // a page over a split pane has the keyboard only while that pane is the focused one
            session.focusSplit(under: pane)
            return
        }
        guard !typing else { return }
        focusSplitPane(session, wantSplit: session.splitFocused)
    }

    /// Move first responder to the split (right) pane on open, or the primary on close, re-asserting over a
    /// short window because the split surface materializes a beat after the toggle and the HSplitView
    /// collapse churns the primary view. `Session.focusTarget(wantSplit:)` owns the cover routing: a
    /// full-coverage scratch/overlay keeps focus on the visible `topmostSurface`, and a pane overlay takes it
    /// for the pane it covers. Either way the caller's `splitFocused` stands, so the right pane shows once
    /// the cover is gone.
    /// `panelPane` names a pane of the session's panel instead. It stays the target while a grab still in flight
    /// moves the panel's own focus, and the loop ends once the panel is out of sight or the pane left it.
    func focusSplitPane(_ session: Session, wantSplit: Bool, panelPane: UUID? = nil, attempt: Int = 0, generation: Int? = nil) {
        // each fresh call SUPERSEDES any in-flight retry loop in the SAME WINDOW: otherwise two calls with
        // opposite targets each run their own 12x30ms `makeFirstResponder` loop, ping-ponging first responder
        // between the panes for ~400ms and redrawing both surfaces per flip (the split-focus flicker). keyed
        // by the owning WINDOW — one NSWindow has one first responder, so a newer focus op supersedes an
        // older loop (last-focus-wins) while other windows never cancel each other's still-materializing
        // retries. the survivor still re-asserts through the split-materialize / reparent churn, a no-op
        // once its target holds focus.
        let gen: Int
        let scope = library.windowID(forSession: session.id) ?? session.id // fall back to session id when windowless
        if let generation {
            guard generation == focusGeneration[scope] else { return } // superseded by a newer op in this window
            gen = generation
        } else {
            gen = (focusGeneration[scope] ?? 0) + 1
            focusGeneration[scope] = gen
        }
        if let panelPane {
            guard showsPanel(session), session.sessionPanel?.panes.contains(where: { $0.id == panelPane }) == true else { return }
        } else if terminalZoomActive(for: session) || !sessionIsSelected(session) {
            return
        }
        if dashboardActive(for: session) { return }
        if pickActive(for: library.windowID(forSession: session.id)) { return }
        // the inline rename field and an open palette own the keyboard. this loop needs the gate because the
        // `.left`/nil reveal routes here (a plain `session status blocked` with no `--pane`), so a sidebar
        // row click followed inside the ~360ms retry window by ⌘R or a palette open would pull first
        // responder off the field and type the name into the terminal. SCOPED to the session's own window
        // like the two gates above: both flags are app-GLOBAL (one `renamePending`, one `PaletteController`
        // shared by every window), so unscoped a frontmost palette would silently skip the responder move
        // for a `session.focus` aimed at a background window, leaving its `splitFocused` and real first
        // responder disagreeing while the control command still reports ok. scoping is safe because only the
        // KEY window receives keystrokes — a background window can still hold an inline editor (rename
        // notifications fan out to every sidebar coordinator), but nobody types into it, a separate defect.
        if library.windowID(forSession: session.id) == library.activeWindowID {
            if renamePending { return }
            if palette?.mode != nil { return }
        }
        // the quick-terminal panel owns focus above EVERY window, not just this session's; its own hide
        // restores the session.
        if quickTerminal.holdsKey { return }
        let pane: OverlayPane = session.scratchActive ? .scratch : wantSplit ? .right : .left
        let pageMayCover = session.coverOverlayVisible || (session.paneOverlayVisible(pane) && session.paneOverlayIsHtml(pane))
        let pageCovers = pageMayCover && HtmlOverlayRegistry.shared.focusCover(of: session)
        let target = panelPane.map { session[panelPane: $0] } ?? session.focusTarget(wantSplit: wantSplit)
        if !pageCovers, let view = target as? GhosttySurfaceView, let window = view.window {
            guard !view.deferFocusToAsk() else { return }
            window.makeFirstResponder(view)
        }
        guard attempt < 12 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.focusSplitPane(session, wantSplit: wantSplit, panelPane: panelPane, attempt: attempt + 1, generation: gen)
        }
    }

    /// focusPanelPane moves the focus between the panes of `session`'s panel, zoomed or not.
    func focusPanelPane(second: Bool, of session: Session) {
        guard let panel = session.visiblePanel, panel.panes.count > 1 else { return }
        session.sessionPanel?.secondFocused = second
        focusSplitPane(session, wantSplit: session.splitFocused, panelPane: panel.panes[second ? 1 : 0].id)
    }

    /// showsPanel says `session`'s panel is on screen in its window: open over the selected session, or zoomed,
    /// which needs no selection.
    func showsPanel(_ session: Session) -> Bool {
        guard session.visiblePanel != nil else { return false }
        guard let zoomed = zoomTarget(for: session) else { return sessionIsSelected(session) }
        return zoomed == .session(session.id, .overlay)
    }

    /// panelOwner is the session whose panel the frontmost window shows.
    var panelOwner: Session? {
        guard let store else { return nil }
        var owner = store.activeSession
        if case .session(let id, .overlay)? = frontmostTerminalZoom?.target { owner = store.session(withID: id) }
        return owner.flatMap { showsPanel($0) ? $0 : nil }
    }

    private func zoomTarget(for session: Session) -> TerminalZoomTarget? {
        library.windowID(forSession: session.id).flatMap { TerminalZoomRegistry.shared.controller(for: $0)?.target }
    }

    /// supersedePaneFocus ends a `focusSplitPane` retry still running in `session`'s window, for a newer owner of
    /// the keyboard such as Find.
    func supersedePaneFocus(for session: Session) {
        focusGeneration[library.windowID(forSession: session.id) ?? session.id, default: 0] += 1
    }

    /// keyboardHolder is the view `session`'s window sends keys to, nil for a text field outside a page or none.
    func keyboardHolder(of session: Session) -> NSView? {
        guard let holder = window(of: session)?.firstResponder as? NSView else { return nil }
        return KeyboardMonitor.pageFocused(holder) || !KeyboardMonitor.editsText(holder) ? holder : nil
    }

    func focusAfterPaneClose(_ session: Session) {
        guard !findHasKeyboard(session) else { return }
        focusSplitPane(session, wantSplit: false)
    }

    /// findHasKeyboard is true while the terminal Find of `session` is on screen and a text field outside any page or
    /// ask is being edited in its window. The searched pane can be hidden, with no window of its own to ask.
    func findHasKeyboard(_ session: Session) -> Bool {
        session.searchActive && !session.searchSurfaceCovered && textFieldHasKeyboard(session)
    }

    /// textFieldHasKeyboard is true while a text field outside any page or ask is being edited in `session`'s window.
    func textFieldHasKeyboard(_ session: Session) -> Bool {
        let responder = window(of: session)?.firstResponder
        return KeyboardMonitor.editsText(responder) && !KeyboardMonitor.pageFocused(responder)
            && !AskEditorBox.isAskEditor(responder)
    }

    /// exitLeavesKeyboard is true when a pane exit must not move the keyboard to `session`: its Find has it, or its
    /// window shows a zoomed terminal or a dashboard that outlives the exit. One that ends with the exit still reads
    /// as open here, and restores focus itself only in the frontmost window.
    func exitLeavesKeyboard(_ session: Session, in store: AppStore) -> Bool {
        if findHasKeyboard(session) { return true }
        guard let windowID = library.windowID(for: store) else { return false }
        if let target = TerminalZoomRegistry.shared.controller(for: windowID)?.target {
            return TerminalZoomController.isTargetValid(target, in: store)
        }
        return DashboardControllerRegistry.shared.controller(for: windowID)?.hasLiveMember(in: store) == true
    }

    /// keepKeyboard returns the keyboard to `holder` after a split change re-hosts its pane, which leaves the window
    /// itself first responder a beat later. Any other view that takes the keyboard meanwhile keeps it, and a terminal
    /// that got covered does not get it back.
    func keepKeyboard(on holder: NSView, of session: Session) {
        let back = KeyboardReturn(to: holder)
        keyboardReturns[session.id] = back
        returnKeyboard(back, of: session)
    }

    private func returnKeyboard(_ back: KeyboardReturn, of session: Session, attempt: Int = 0) {
        guard keyboardReturns[session.id] === back else { return }
        let holder = back.holder
        guard attempt <= 12, let window = window(of: session), sessionIsSelected(session), !terminalZoomActive(for: session),
              !dashboardActive(for: session), !(holder is GhosttySurfaceView) || session.topmostSurface === holder,
              window.firstResponder === holder || window.firstResponder === window else {
            keyboardReturns[session.id] = nil
            return
        }
        if window.firstResponder === window {
            if holder.window === window { window.makeFirstResponder(holder) }
            // a page's text field is built again with its pane, and only the page can find the new one
            if holder.window == nil { HtmlOverlayRegistry.shared.focusCover(of: session, placing: back.field) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.returnKeyboard(back, of: session, attempt: attempt + 1)
        }
    }

    func remotePanesMoved(_ session: Session) {
        guard sessionIsSelected(session), !terminalZoomActive(for: session), !dashboardActive(for: session),
              let holder = keyboardHolder(of: session) else { return }
        if (holder as? GhosttySurfaceView)?.isDestroyed == true {
            HtmlOverlayRegistry.shared.refocus(session)
        } else {
            keepKeyboard(on: holder, of: session)
        }
    }

    private func window(of session: Session) -> NSWindow? {
        guard let id = library.windowID(forSession: session.id) else { return nil }
        return NSApp.windows.first { WindowRegistry.shared.windowID(for: $0) == id }
    }

    /// Bring a session/pane to the foreground from a notification click: surface the owning window (reopening
    /// a closed one), select the session (clearing its unseen badge and deriving its workspace), and focus
    /// the firing pane. Stale-safe: a session in an open window resolves directly, an unknown window/session
    /// leaves the app active (the caller has activated it), and a `.split` pane that is no longer split falls
    /// back to the primary. `isControl` marks a control `notify`, which names no pane.
    func reveal(windowID: UUID, sessionID: UUID, pane: PaneRole, isControl: Bool = false) {
        if let store = library.store(forSession: sessionID) {
            revealSession(sessionID, pane: pane, isControl: isControl, in: store)
            return
        }
        // window closed: reopen it, then select once its store has loaded (the surface materializes a beat
        // after the window appears, so retry like `focusSplitPane` does).
        guard library.windows.contains(where: { $0.id == windowID }) else { return }
        openWindow?(windowID)
        revealAfterOpen(windowID: windowID, sessionID: sessionID, pane: pane, isControl: isControl)
    }

    /// Polls for a reopened window's store to load, then reveals the session. Bounded, so a stale id (the
    /// window never materializes) gives up instead of looping forever.
    private func revealAfterOpen(windowID: UUID, sessionID: UUID, pane: PaneRole, isControl: Bool, attempt: Int = 0) {
        if let store = library.store(for: windowID), store.session(withID: sessionID) != nil {
            revealSession(sessionID, pane: pane, isControl: isControl, in: store)
            return
        }
        guard attempt < 30 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.revealAfterOpen(windowID: windowID, sessionID: sessionID, pane: pane, isControl: isControl, attempt: attempt + 1)
        }
    }

    private func revealSession(_ sessionID: UUID, pane: PaneRole, isControl: Bool, in store: AppStore) {
        guard let session = store.session(withID: sessionID) else { return }
        let windowID = library.windowID(forSession: session.id)
        // a banner click is an explicit "take me there", so exit a zoomed owning window first, or the
        // selection changes behind the opaque zoom layer and the click looks dead (every other UI entry point
        // is gated or exits zoom).
        if let windowID, let zoom = TerminalZoomRegistry.shared.controller(for: windowID), zoom.target != nil {
            zoom.clear()
        }
        // raise the owning window, which `makeFirstResponder` does not: `NSApp.activate` in the notification
        // handler brings the APP forward, not a window minimized to the Dock or behind another, so the
        // selection would change invisibly. the closed-window branch already raises via `openWindow`.
        if let windowID { WindowRegistry.shared.raise(windowID) }
        // a banner click is a user-initiated selection: note activity on the SAME (owning) store it selects
        // into — reveal can cross windows — so it buys the full idle grace before auto-follow pulls away.
        store.noteUserActivity()
        store.openSession(session.id)
        let wantSplit = pane == .split && session.hasSplit
        if !isControl, pane != .overlay {
            session.choosePane(split: wantSplit)
        } else if session.splitFocused {
            // a banner naming no pane moves to the primary, which ends a pick of the split but is none itself
            session.splitFocused = false
            session.dropPaneChoice()
        }
        focusSplitPane(session, wantSplit: wantSplit)
    }
}
