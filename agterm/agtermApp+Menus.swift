import agtermCore
import AppKit
import SwiftUI

extension agtermApp {
    /// shortcut returns the resolved menu binding for a built-in action; `AppDelegate.applyStockMenuChords`
    /// reconciles stock collisions.
    private func shortcut(for action: Action) -> KeyboardShortcut? {
        settingsModel.keymap.equivalent(for: action).map(Self.toShortcut)
    }

    /// Map a host-free `Chord` to a SwiftUI `KeyboardShortcut` — the menu-side mirror of the runner's
    /// `NSEvent`→`Chord` mapping. The base key is a printable `Character` or a named key; modifiers map 1:1.
    static func toShortcut(_ chord: Chord) -> KeyboardShortcut {
        let key: KeyEquivalent
        switch chord.key {
        case "tab": key = .tab
        case "space": key = .space
        case "return": key = .return
        case "delete": key = .delete
        case "left": key = .leftArrow
        case "right": key = .rightArrow
        case "up": key = .upArrow
        case "down": key = .downArrow
        default:
            if bindableFunctionKeys.contains(chord.key), let number = Int(chord.key.dropFirst()),
               let scalar = UnicodeScalar(0xF703 + number) {
                key = KeyEquivalent(Character(scalar))
            } else {
                key = KeyEquivalent(Character(chord.key))
            }
        }
        var modifiers: EventModifiers = []
        if chord.mods.contains(.control) { modifiers.insert(.control) }
        if chord.mods.contains(.command) { modifiers.insert(.command) }
        if chord.mods.contains(.option) { modifiers.insert(.option) }
        if chord.mods.contains(.shift) { modifiers.insert(.shift) }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    /// Whether `close_session` currently holds ⌘W, read live rather than off the deferred menu equivalent.
    /// `AppDelegate.applyCloseSessionChord` splits the chord on the same condition.
    private var closeSessionOwnsCommandW: Bool {
        settingsModel.keymap.equivalent(for: .closeSession) == Chord(mods: [.command], key: "w")
    }

    private func recentTitle(_ item: RecentClosedItem) -> String {
        guard let subtitle = item.subtitle, !subtitle.isEmpty else { return item.title }
        return "\(item.title) - \(subtitle)"
    }

    private func recentTitle(_ item: ControlRecentItem) -> String {
        guard let subtitle = item.subtitle, !subtitle.isEmpty else { return item.title }
        return "\(item.title) - \(subtitle)"
    }

    /// snoozedMenu is Navigate ▸ Snoozed (N): every open window's snoozed sessions, soonest return first, each with
    /// its actions; disabled as "Snoozed" when none is.
    @ViewBuilder private func snoozedMenu(modalActive: Bool) -> some View {
        let entries = library.snoozedAcrossWindows
        Menu(entries.isEmpty ? "Snoozed" : "Snoozed (\(entries.count))") {
            ForEach(entries) { entry in
                let row = SnoozedRow(entry)
                Menu {
                    SnoozedActionsMenu(row: row, actions: actions)
                } label: {
                    Text(library.attentionLabel(entry))
                    Text(actions.snoozedDetail(entry))
                }
                .disabled(!actions.canActOnSnoozed(row))
            }
        }
        .disabled(entries.isEmpty || modalActive)
    }

    /// localRecentMenu lists this Mac's closed sessions and workspaces, and the closed rows attached from other hosts.
    @ViewBuilder private var localRecentMenu: some View {
        let recentSessions = library.recentClosedItems.filter { $0.kind == .session }
        let recentWorkspaces = library.recentClosedItems.filter { $0.kind == .workspace }
        let attached = library.remoteRecentClosedItems
        if recentSessions.isEmpty && recentWorkspaces.isEmpty && attached.isEmpty {
            Text("No Recent Items")
        } else {
            if !recentSessions.isEmpty {
                Section("Sessions") {
                    ForEach(recentSessions) { item in
                        Button(recentTitle(item)) { actions.openRecentClosed(item.id) }
                    }
                }
            }
            if !recentWorkspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(recentWorkspaces) { item in
                        Button(recentTitle(item)) { actions.openRecentClosed(item.id) }
                    }
                }
            }
            if !attached.isEmpty {
                Section("Remote Sessions") {
                    ForEach(attached) { item in
                        Button("\(item.name) - \(item.host)") { actions.openAttachedRecent(item.id) }
                    }
                }
            }
            Divider()
            Button("Clear Menu") { actions.clearRecentClosedItems() }
        }
    }

    /// serverRecentMenu lists a server window's closed sessions and workspaces, kept by its server.
    @ViewBuilder private func serverRecentMenu(_ items: [ControlRecentItem]) -> some View {
        let sessions = items.filter { $0.kind == RecentClosedKind.session.rawValue }
        let workspaces = items.filter { $0.kind == RecentClosedKind.workspace.rawValue }
        if items.isEmpty {
            Text("No Recent Items")
        } else {
            if !sessions.isEmpty {
                Section("Sessions") {
                    ForEach(sessions, id: \.id) { item in
                        Button(recentTitle(item)) { actions.openServerRecent(item.id) }
                    }
                }
            }
            if !workspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(workspaces, id: \.id) { item in
                        Button(recentTitle(item)) { actions.openServerRecent(item.id) }
                    }
                }
            }
            Divider()
            Button("Clear Menu") { actions.clearServerRecent() }
        }
    }

    @CommandsBuilder
    var appCommands: some Commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Agterm") { showAboutPanel() }
                Button("Check for Updates…") { updates.checkForUpdates() }
                    .disabled(!updates.canCheck)
            }
            // the reset quits and reopens the app, so it shares Quit's group rather than sitting in Help beside
            // the installers.
            CommandGroup(before: .appTermination) {
                if liveReset.menuVisible {
                    Button { liveReset.runFromMenu() } label: { Label("Reset Live Sessions…", systemImage: "arrow.counterclockwise") }
                }
            }
            // Keep native Edit commands for field editors. Reopen Closed Item has no menu
            // equivalent. The dispatcher claims ⌘Z only outside text and page responders.
            // File: replace the default "New" group with agterm's creation/management actions, grouped by
            // entity into Window, Workspace, Session. System Close / Close All stay below in their own group.
            CommandGroup(replacing: .newItem) {
                // every item backed by a `Action` reads `isEnabled(in:)` — the SINGLE predicate the
                // palette row and a keymap.conf alternative on the same action read too, so an item cannot
                // grow a term the other two miss. `modalActive` remains for the items with no palette row:
                // zoom, the dashboard grid or a topmost native picker covers the deck, and neither a click
                // nor a key equivalent may mutate what it hides.
                let context = actions.actionContext
                let modalActive = context.modalActive
                // Window: Open Window lists the library with a checkmark on already-open ones (picking a
                // closed one opens it, an open one raises it). Delete is disabled with one window left.
                Button(for: .newWindow, "New Window") { actions.newWindow() }
                    .keyboardShortcut(shortcut(for: .newWindow))
                    .disabled(!Action.newWindow.isEnabled(in: context))
                Menu("Open Window") {
                    ForEach(library.windows) { window in
                        Button {
                            actions.openWindow(window.id)
                        } label: {
                            if library.isOpen(window.id) {
                                Label(window.name, systemImage: "checkmark")
                            } else {
                                Text(window.name)
                            }
                        }
                    }
                }
                .disabled(modalActive)
                Button(for: .renameWindow, "Rename Window…") { actions.renameActiveWindow() }
                    .keyboardShortcut(shortcut(for: .renameWindow))
                    .disabled(!Action.renameWindow.isEnabled(in: context))
                Button(for: .deleteWindow, "Delete Window") { actions.deleteActiveWindow() }
                    .keyboardShortcut(shortcut(for: .deleteWindow))
                    .disabled(!Action.deleteWindow.isEnabled(in: context))

                Divider()
                // Workspace.
                Button(for: .newWorkspace, "New Workspace") { actions.newWorkspace() }
                    .keyboardShortcut(shortcut(for: .newWorkspace))
                    .disabled(!Action.newWorkspace.isEnabled(in: context))
                Button(for: .renameWorkspace, "Rename Workspace") { actions.renameActiveWorkspace() }
                    .keyboardShortcut(shortcut(for: .renameWorkspace))
                    .disabled(!Action.renameWorkspace.isEnabled(in: context))
                Button(for: .deleteWorkspace, "Delete Workspace") { actions.deleteActiveWorkspace() }
                    .keyboardShortcut(shortcut(for: .deleteWorkspace))
                    .disabled(!Action.deleteWorkspace.isEnabled(in: context))

                Divider()
                // Session.
                Button(for: .newSession, "New Session") { actions.newSession() }
                    .keyboardShortcut(shortcut(for: .newSession))
                    .disabled(!Action.newSession.isEnabled(in: context))
                Button(for: .newRootSession, "New Top-Level Session") { actions.newRootSession() }
                    .keyboardShortcut(shortcut(for: .newRootSession))
                    .disabled(!Action.newRootSession.isEnabled(in: context))
                Button(for: .openDirectory, "Open Directory…") { actions.openDirectory() }
                    .keyboardShortcut(shortcut(for: .openDirectory))
                    .disabled(!Action.openDirectory.isEnabled(in: context))
                Divider()
                Button(for: .attachRemote, "Attach Remote…") { actions.attachRemote() }
                    .keyboardShortcut(shortcut(for: .attachRemote))
                    .disabled(!Action.attachRemote.isEnabled(in: context))
                Button(for: .attachRemoteAttention, "Attach Remote Attention…") { actions.attachRemote(scope: .attention) }
                    .keyboardShortcut(shortcut(for: .attachRemoteAttention))
                    .disabled(!Action.attachRemoteAttention.isEnabled(in: context))
                Button(for: .newRemoteSession, "New Remote Session…") { actions.newRemoteSession() }
                    .keyboardShortcut(shortcut(for: .newRemoteSession))
                    .disabled(!Action.newRemoteSession.isEnabled(in: context))
                Button(for: .openRemoteWindow, "Open Remote Window…") { actions.openRemoteWindow() }
                    .keyboardShortcut(shortcut(for: .openRemoteWindow))
                    .disabled(!Action.openRemoteWindow.isEnabled(in: context))
                Divider()
                Button(for: .detachedSessions, "Detached Sessions…") { actions.openDetachedSessions() }
                    .keyboardShortcut(shortcut(for: .detachedSessions))
                    .disabled(!Action.detachedSessions.isEnabled(in: context))
                Menu("Open Recent") {
                    if let server = actions.serverRecentItems {
                        serverRecentMenu(server)
                    } else {
                        localRecentMenu
                    }
                }
                .disabled(!context.hasRecentClosed || modalActive)
                Button(for: .reopenRecent, "Reopen Last Closed Item") { actions.openLatestRecentClosed() }
                    .keyboardShortcut(shortcut(for: .reopenRecent))
                    .disabled(!Action.reopenRecent.isEnabled(in: context))
                Button(for: .renameSession, "Rename Session") { actions.renameActiveSession() }
                    .keyboardShortcut(shortcut(for: .renameSession))
                    .disabled(!Action.renameSession.isEnabled(in: context))
                Button(for: .duplicateSession, "Duplicate Session") { actions.duplicateActiveSession() }
                    .keyboardShortcut(shortcut(for: .duplicateSession))
                    .disabled(!Action.duplicateSession.isEnabled(in: context))
                Divider()
                Button(for: .newCompanion, "New Companion") { actions.newCompanionOfActiveSession() }
                    .keyboardShortcut(shortcut(for: .newCompanion))
                    .disabled(!Action.newCompanion.isEnabled(in: context))
                Button(for: .duplicateCompanion, "Duplicate as Companion") { actions.duplicateActiveSessionAsCompanion() }
                    .keyboardShortcut(shortcut(for: .duplicateCompanion))
                    .disabled(!Action.duplicateCompanion.isEnabled(in: context))
                Button(for: .convertCompanion, "Convert to Companion") { actions.convertActiveSessionToCompanion() }
                    .keyboardShortcut(shortcut(for: .convertCompanion))
                    .disabled(!Action.convertCompanion.isEnabled(in: context))
                Divider()
                Button("Reveal in Finder") { actions.revealActiveSessionInFinder() }
                    .disabled(!actions.canRevealActiveSessionInFinder)
                Button(for: .closeSession, "Close Session") {
                    // an auxiliary key window — Settings, the About panel, an open/save panel — is not part of
                    // any terminal deck, so ⌘W there keeps its standard meaning and closes THAT window. It can
                    // only come from here: `applyCloseSessionChord` strips ⌘W off the stock File ▸ Close item
                    // while close_session owns the chord, so without this rung the keystroke falls through to
                    // the deck behind the panel and takes a session with it (issue #401). Same predicate as
                    // `CustomCommandRunner`'s no-surface gate. A nil key window keeps the deck behavior.
                    // Gated on close_session still holding ⌘W: rebound off it, the stock item takes the chord
                    // back and an auxiliary window closes itself, so the new chord means only what it says.
                    // the quick-terminal panel is the one unregistered key window that is NOT auxiliary: it is
                    // a cover, and `closeActiveSession`'s top two rungs exist to un-zoom then hide it. It also
                    // has no close button (borderless), so `performClose` would only beep.
                    if closeSessionOwnsCommandW, let key = NSApp.keyWindow, !WindowRegistry.shared.contains(key),
                       !(key is QuickTerminalPanel) {
                        key.performClose(nil)
                        return
                    }
                    // dismiss any cover (quick terminal / overlay / scratch) or close the active session; only
                    // when it handled nothing (no cover, no session) fall back to the window.
                    actions.closeActiveSessionOrWindow(NSApp.keyWindow)
                }
                .keyboardShortcut(shortcut(for: .closeSession))
                .disabled(!Action.closeSession.isEnabled(in: context))
                Button("Reopen Closed Item") { actions.undoClose() }
                    .disabled(!Action.undoClose.isEnabled(in: context))
                Button(for: .clearStatus, "Clear Status") { actions.clearActiveSessionStatus() }
                    .keyboardShortcut(shortcut(for: .clearStatus))
                    .disabled(!Action.clearStatus.isEnabled(in: context))
                Menu("Snooze") {
                    ForEach(Action.paletteOrder.filter { $0.snoozePreset != nil }, id: \.self) { command in
                        Button(for: command, SessionSnooze.presetTitle(command.snoozePreset ?? "")) {
                            actions.snoozeActiveSession(preset: command.snoozePreset ?? "")
                        }
                        .keyboardShortcut(shortcut(for: command))
                        .disabled(!command.isEnabled(in: context))
                    }
                }
                .disabled(!Action.snooze1h.isEnabled(in: context))
                Divider()
                // open keymap.conf in $EDITOR in a 95% overlay over the active session; reloads when the
                // editor exits. keyless, like Reload Keymap.
                Button { actions.editKeymap() } label: { Label("Edit Keymap…", systemImage: "pencil") }
                    .disabled(!Action.editKeymap.isEnabled(in: context))
                // re-read keymap.conf and apply — menu shortcuts, runner and palette rebuild. keyless.
                Button { actions.reloadKeymap() } label: { Label("Reload Keymap", systemImage: "keyboard") }
                    .disabled(!Action.reloadKeymap.isEnabled(in: context))
                Button { actions.editHooks() } label: { Label("Edit Hooks…", systemImage: "pencil.and.list.clipboard") }
                    .disabled(!Action.editHooks.isEnabled(in: context))
                Button { actions.reloadHooks() } label: { Label("Reload Hooks", systemImage: "bolt.horizontal") }
                    .disabled(!Action.reloadHooks.isEnabled(in: context))
                // open the agterm-scoped ghostty.conf in $EDITOR in a 95% overlay; reloads on editor exit.
                Button { actions.editGhosttyConfig() } label: { Label("Edit ghostty.conf…", systemImage: "slider.horizontal.3") }
                    .disabled(!Action.editGhosttyConfig.isEnabled(in: context))
                // re-read ghostty.conf and rebroadcast to every surface; banner-warns on a malformed file.
                Button { actions.reloadGhosttyConfig() } label: { Label("Reload Config", systemImage: "arrow.clockwise") }
                    .disabled(!Action.reloadConfig.isEnabled(in: context))
                // remotes.conf is watched, so it has no Reload item.
                Button { actions.editRemotes() } label: { Label("Edit Remotes…", systemImage: "network") }
                    .disabled(!Action.editRemotes.isEnabled(in: context))
            }
            // View: font zoom (on the focused terminal), the status-bar toggle, split / quick terminal /
            // palettes. Every item needs an SF Symbol: one iconless item renders as a blank, indented slot
            // beside the icon column its neighbours reserve.
            CommandGroup(after: .toolbar) {
                // the File group's predicate, mirrored. Every item here has a palette row, so none needs the
                // bare modal term.
                let context = actions.actionContext
                Button(for: .increaseFontSize) { actions.increaseFontSize() } label: { Label("Increase Font Size", systemImage: "textformat.size.larger") }
                    .keyboardShortcut(shortcut(for: .increaseFontSize))
                    .disabled(!Action.increaseFontSize.isEnabled(in: context))
                Button(for: .decreaseFontSize) { actions.decreaseFontSize() } label: { Label("Decrease Font Size", systemImage: "textformat.size.smaller") }
                    .keyboardShortcut(shortcut(for: .decreaseFontSize))
                    .disabled(!Action.decreaseFontSize.isEnabled(in: context))
                Button(for: .resetFontSize) { actions.resetFontSize() } label: { Label("Actual Size", systemImage: "textformat.size") }
                    .keyboardShortcut(shortcut(for: .resetFontSize))
                    .disabled(!Action.resetFontSize.isEnabled(in: context))
                // open the live-preview theme picker (the .themes palette). keyless by default, rebindable
                // via select_theme; the control half is theme.set / theme.list.
                Button(for: .selectTheme) { actions.openThemePalette() } label: { Label("Select Theme…", systemImage: "paintpalette") }
                    .keyboardShortcut(shortcut(for: .selectTheme))
                    .disabled(!Action.selectTheme.isEnabled(in: context))
                Divider()
                let sidebarShown = library.activeStore?.sidebarVisible ?? true
                Button(for: .toggleSidebar) { actions.toggleSidebar() } label: {
                    Label(sidebarShown ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left")
                }
                .keyboardShortcut(shortcut(for: .toggleSidebar))
                .disabled(!Action.toggleSidebar.isEnabled(in: context))
                // expand every workspace / collapse all but the active one. plain keyless items, disabled
                // under the flat flagged list, where there are no workspace rows; control sidebar.expand/collapse.
                Button { actions.expandAllWorkspaces() } label: { Label("Expand Workspaces", systemImage: "chevron.down") }
                    .disabled(!Action.expandWorkspaces.isEnabled(in: context))
                Button { actions.collapseOtherWorkspaces() } label: { Label("Collapse Workspaces", systemImage: "chevron.right") }
                    .disabled(!Action.collapseWorkspaces.isEnabled(in: context))
                // fold the current workspace alone — the one row the two items above never fold, since
                // Collapse Workspaces keeps it open. keyless, rebindable via toggle_workspace_collapse;
                // control workspace.collapse/.expand. the label tracks the toggle.
                Button(for: .toggleWorkspaceCollapse) { actions.toggleActiveWorkspaceCollapse() } label: {
                    Label(Action.toggleWorkspaceCollapse.title(in: context),
                          systemImage: context.activeWorkspaceCollapsed ? "chevron.down.square" : "chevron.right.square")
                }
                .keyboardShortcut(shortcut(for: .toggleWorkspaceCollapse))
                .disabled(!Action.toggleWorkspaceCollapse.isEnabled(in: context))
                // flip the sidebar between the workspace tree and the flagged working-set view. one
                // 2-state item, keyless by default (rebindable via toggle_flagged_view); control sidebar.mode.
                // disabled with nothing to show (tree mode + no flags), live in flagged mode and a projection so it can
                // always switch back to the tree.
                let flaggedMode = library.activeStore.map { !$0.showsOrdinaryTree } == true
                Button(for: .toggleFlaggedView) { actions.toggleFlaggedView() } label: {
                    Label(flaggedMode ? "Show All Sessions" : "Show Flagged Sessions", systemImage: "flag")
                }
                .keyboardShortcut(shortcut(for: .toggleFlaggedView))
                .disabled(!Action.toggleFlaggedView.isEnabled(in: context))
                let sessionFlagged = library.activeStore?.activeSession?.flagged == true
                Button(for: .toggleFlag) { actions.toggleFlagActiveSession() } label: {
                    Label(sessionFlagged ? "Unflag Session" : "Flag Session", systemImage: "flag.badge.ellipsis")
                }
                .keyboardShortcut(shortcut(for: .toggleFlag))
                .disabled(!Action.toggleFlag.isEnabled(in: context))
                Button { actions.clearFlags() } label: { Label("Clear Flagged", systemImage: "flag.slash") }
                    .disabled(!Action.clearFlagged.isEnabled(in: context))
                Button(for: .editFlaggedSessions) { actions.openFlaggedEditor() } label: {
                    Label("Edit Flagged Sessions…", systemImage: "flag")
                }
                .keyboardShortcut(shortcut(for: .editFlaggedSessions))
                .disabled(!Action.editFlaggedSessions.isEnabled(in: context))
                // collapse the tree to the current workspace's subtree (or unfocus when already focused).
                // keyless, rebindable via focus_workspace; control workspace.focus. the label tracks the toggle.
                let focusStore = library.activeStore
                Button(for: .focusWorkspace) { actions.focusActiveWorkspace() } label: {
                    Label("\(focusStore?.isCurrentWorkspaceSoleFocus == true ? "Unfocus" : "Focus") \(context.focusNoun)",
                          systemImage: "scope")
                }
                .keyboardShortcut(shortcut(for: .focusWorkspace))
                .disabled(!Action.focusWorkspace.isEnabled(in: context))
                // the ADDITIVE sibling of Focus Workspace: mark the current workspace without dropping the
                // other members, so a working set can be built from the menu. plain keyless item; control
                // workspace.focus add. disabled once the workspace is marked, where it would be a silent
                // no-op (the row menu flips to "Remove from Focus", having a clicked row). membership is
                // NOT gated on sidebar mode here or in the palette, matching its focus siblings.
                Button { actions.addActiveWorkspaceToFocus() } label: {
                    Label(Action.addWorkspaceToFocus.title(in: context), systemImage: "square.grid.2x2")
                }
                .disabled(!Action.addWorkspaceToFocus.isEnabled(in: context))
                // apply or suspend the filter without losing the marked set — the menu twin of the bottom-bar
                // grid toggle, disabled on an empty set (the store refuses one); control workspace.filter.
                Button(for: .toggleWorkspaceFilter) { actions.toggleFocusFilter() } label: {
                    Label("Toggle Workspace Filter", systemImage: "square.grid.2x2")
                }
                .keyboardShortcut(shortcut(for: .toggleWorkspaceFilter))
                .disabled(!Action.toggleWorkspaceFilter.isEnabled(in: context))
                // plain (non-Action) clear, like Clear Flagged; the bottom-bar toggle is primary.
                Button { actions.clearFocus() } label: { Label("Clear Focus", systemImage: "scope") }
                    .disabled(!Action.clearFocus.isEnabled(in: context))
                Button(for: .editFocusedWorkspaces) { actions.openFocusEditor() } label: {
                    Label("Edit Focused Workspaces…", systemImage: "square.grid.2x2")
                }
                .keyboardShortcut(shortcut(for: .editFocusedWorkspaces))
                .disabled(!Action.editFocusedWorkspaces.isEnabled(in: context))
                Button(for: .toggleSplit) { actions.toggleSplit() } label: {
                    Label("Toggle Vertical Split", systemImage: "rectangle.split.2x1")
                }
                .keyboardShortcut(shortcut(for: .toggleSplit))
                .disabled(!Action.toggleSplit.isEnabled(in: context))
                Button(for: .toggleHorizontalSplit) { actions.toggleHorizontalSplit() } label: {
                    Label("Toggle Horizontal Split", systemImage: "rectangle.split.1x2")
                }
                .keyboardShortcut(shortcut(for: .toggleHorizontalSplit))
                .disabled(!Action.toggleHorizontalSplit.isEnabled(in: context))
                Button { actions.swapActiveSessionPanes() } label: {
                    Label("Swap Panes", systemImage: "arrow.left.arrow.right")
                }
                .disabled(!Action.swapPanes.isEnabled(in: context))
                let scratchShown = library.activeStore?.activeSession?.scratchActive == true
                Button(for: .toggleScratch) { actions.toggleScratch() } label: {
                    // static neutral icon like the Split menu item above; state is shown by the label text.
                    Label(scratchShown ? "Hide Scratch" : "Show Scratch", systemImage: "rectangle")
                }
                .keyboardShortcut(shortcut(for: .toggleScratch))
                .disabled(!Action.toggleScratch.isEnabled(in: context))
                let overlaySession = library.activeStore?.activeSession
                let overlaysShown = overlaySession?.anyOverlayShown(nil) ?? true
                Button(for: .toggleOverlay) { actions.toggleOverlays() } label: {
                    Label(overlaysShown ? "Hide Overlays" : "Show Overlays", systemImage: "rectangle.on.rectangle")
                }
                .keyboardShortcut(shortcut(for: .toggleOverlay))
                .disabled(!Action.toggleOverlay.isEnabled(in: context))
                // a disabled item keeps no chord, or DisabledMenuChord would take ⌘R from the terminal
                let pageReloadable = Action.reloadPage.isEnabled(in: context)
                Button(for: .reloadPage) { actions.reloadPage() } label: { Label("Reload Page", systemImage: "arrow.clockwise") }
                    .keyboardShortcut(pageReloadable && actions.pageReloadChordAllowed ? shortcut(for: .reloadPage) : nil)
                    .disabled(!pageReloadable)
                // search the focused terminal's scrollback. data-driven shortcut (⌘F default), no hardcoded
                // literal; the bar's open/close toggle lives in onSearchStart.
                Button(for: .toggleSearch) { actions.toggleSearch() } label: { Label("Find…", systemImage: "magnifyingglass") }
                    .keyboardShortcut(shortcut(for: .toggleSearch))
                    .disabled(!Action.toggleSearch.isEnabled(in: context))
                Button(for: .quickTerminal) { actions.toggleQuickTerminal() } label: { Label("Quick Terminal", systemImage: "terminal") }
                    .keyboardShortcut(shortcut(for: .quickTerminal))
                    .disabled(!Action.quickTerminal.isEnabled(in: context))
                Button(for: .toggleTerminalZoom) { actions.toggleTerminalZoom() } label: { Label("Toggle Terminal Zoom", systemImage: "arrow.up.left.and.arrow.down.right") }
                    .keyboardShortcut(shortcut(for: .toggleTerminalZoom))
                    .disabled(!Action.toggleTerminalZoom.isEnabled(in: context))
                Divider()
                // NO full screen item: AppKit appends its own "Enter Full Screen" (`toggleFullScreen:`,
                // Globe+F) below this menu whenever it is displayed, and nothing suppresses it — removal
                // before the injection is undone and afterwards changes only the model, since the menu is
                // already snapshotted for display; `NSFullScreenMenuItemEverywhere` is ignored on macOS 26;
                // and adopting the selector on an item of our own does not stop it either. An item here is
                // therefore a visible duplicate. The rebindable `toggle_fullscreen` chord is matched in
                // `CustomCommandRunner` instead, and the action palette still offers Toggle Full Screen.
            }
            // a dedicated Navigate menu keeps the View menu scannable: selection/focus movement between
            // sessions and split panes lives here, driving the SAME AppActions the View menu does, with the
            // control API / palette / keymap surfaces untouched.
            CommandMenu("Navigate") {
                // the File/View predicate and modal gate, mirrored.
                let context = actions.actionContext
                let modalActive = context.modalActive
                Button(for: .sessionPalette) { actions.toggleSessionPalette() } label: { Label("Go to Session", systemImage: "rectangle.stack") }
                    .keyboardShortcut(shortcut(for: .sessionPalette))
                    .disabled(!Action.sessionPalette.isEnabled(in: context))
                Button(for: .commandPalette) { actions.toggleActionPalette() } label: { Label("Command Palette", systemImage: "command") }
                    .keyboardShortcut(shortcut(for: .commandPalette))
                    .disabled(!Action.commandPalette.isEnabled(in: context))
                Button(for: .customCommandPalette) { actions.toggleCustomCommandPalette() } label: { Label("Custom Commands", systemImage: "terminal") }
                    .keyboardShortcut(shortcut(for: .customCommandPalette))
                    .disabled(!Action.customCommandPalette.isEnabled(in: context))
                Button(for: .showAttention) { actions.toggleAttentionPalette() } label: { Label("Go to Attention…", systemImage: "bell") }
                    .keyboardShortcut(shortcut(for: .showAttention))
                    .disabled(!Action.showAttention.isEnabled(in: context))
                Button(for: .goToSnoozed) { actions.toggleSnoozedPalette() } label: { Label("Go to Snoozed…", systemImage: "moon.zzz") }
                    .keyboardShortcut(shortcut(for: .goToSnoozed))
                    .disabled(!Action.goToSnoozed.isEnabled(in: context))
                snoozedMenu(modalActive: modalActive)
                Button(for: .dashboard) { actions.toggleDashboard() } label: { Label("Dashboard", systemImage: "rectangle.split.2x2") }
                    .keyboardShortcut(shortcut(for: .dashboard))
                    // the predicate spares this one the dashboard's own term: its shortcut stays the open grid's
                    // close escape hatch, while zoom and a topmost native picker still block the toggle.
                    .disabled(!Action.dashboard.isEnabled(in: context))
                Divider()
                // step between sessions in the sidebar's flattened order. prev/next ride ⌥⌘↑/↓, NOT bare
                // ⌘+arrows (which shadow text-field caret nav in rename/palette/settings fields), and
                // complement the ⌥⌘←/→ pane focus below. first/last get no key.
                Button(for: .previousSession) { actions.selectPreviousSession() } label: { Label("Previous Session", systemImage: "chevron.up") }
                    .keyboardShortcut(shortcut(for: .previousSession))
                    .disabled(!Action.previousSession.isEnabled(in: context))
                Button(for: .nextSession) { actions.selectNextSession() } label: { Label("Next Session", systemImage: "chevron.down") }
                    .keyboardShortcut(shortcut(for: .nextSession))
                    .disabled(!Action.nextSession.isEnabled(in: context))
                // step only through sessions needing attention (blocked/completed glyphs, plus active when the
                // Navigation setting includes it), wrapping.
                Button(for: .previousAttentionSession) { actions.selectPreviousAttentionSession() } label: { Label("Previous Attention Session", systemImage: "chevron.up.circle") }
                    .keyboardShortcut(shortcut(for: .previousAttentionSession))
                    .disabled(!Action.previousAttentionSession.isEnabled(in: context))
                Button(for: .nextAttentionSession) { actions.selectNextAttentionSession() } label: { Label("Next Attention Session", systemImage: "chevron.down.circle") }
                    .keyboardShortcut(shortcut(for: .nextAttentionSession))
                    .disabled(!Action.nextAttentionSession.isEnabled(in: context))
                Button(for: .firstSession) { actions.selectFirstSession() } label: { Label("First Session", systemImage: "arrow.up.to.line") }
                    .keyboardShortcut(shortcut(for: .firstSession))
                    .disabled(!Action.firstSession.isEnabled(in: context))
                Button(for: .lastSession) { actions.selectLastSession() } label: { Label("Last Session", systemImage: "arrow.down.to.line") }
                    .keyboardShortcut(shortcut(for: .lastSession))
                    .disabled(!Action.lastSession.isEnabled(in: context))
                Button(for: .sessionBack) { actions.selectSessionBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .keyboardShortcut(shortcut(for: .sessionBack))
                    .disabled(!Action.sessionBack.isEnabled(in: context))
                Button(for: .sessionForward) { actions.selectSessionForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .keyboardShortcut(shortcut(for: .sessionForward))
                    .disabled(!Action.sessionForward.isEnabled(in: context))
                // step between WORKSPACES, landing on each one's first session. keyless, rebindable via
                // previous_workspace/next_workspace; control workspace.go. ordinary tree only, narrower than
                // the expansion items in View: `AppStore.canStepWorkspaces` owns why.
                Button(for: .previousWorkspace) { actions.selectPreviousWorkspace() } label: {
                    Label("Previous Workspace", systemImage: "chevron.up.2")
                }
                .keyboardShortcut(shortcut(for: .previousWorkspace))
                .disabled(!Action.previousWorkspace.isEnabled(in: context))
                Button(for: .nextWorkspace) { actions.selectNextWorkspace() } label: {
                    Label("Next Workspace", systemImage: "chevron.down.2")
                }
                .keyboardShortcut(shortcut(for: .nextWorkspace))
                .disabled(!Action.nextWorkspace.isEnabled(in: context))
                // step between OPEN windows, wrapping and raising each in turn — a CLOSED entry is not a
                // candidate, File > Open Window being the surface that opens one. keyless, rebindable via
                // previous_window/next_window; control window.go. horizontal chevrons, since the vertical
                // ones are taken by the two levels inside a window.
                Button(for: .previousWindow) { actions.selectPreviousWindow() } label: {
                    Label("Previous Window", systemImage: "chevron.left.2")
                }
                .keyboardShortcut(shortcut(for: .previousWindow))
                .disabled(!Action.previousWindow.isEnabled(in: context))
                Button(for: .nextWindow) { actions.selectNextWindow() } label: {
                    Label("Next Window", systemImage: "chevron.right.2")
                }
                .keyboardShortcut(shortcut(for: .nextWindow))
                .disabled(!Action.nextWindow.isEnabled(in: context))
                Divider()
                let topBottom = library.activeStore?.activeSession?.splitAxis == .topBottom
                Button(for: .focusLeftPane) { actions.focusPane(.main) } label: {
                    Label(topBottom ? "Focus Top Pane" : "Focus Left Pane",
                          systemImage: topBottom ? "rectangle.tophalf.filled" : "rectangle.lefthalf.filled")
                }
                .keyboardShortcut(shortcut(for: .focusLeftPane))
                .disabled(!Action.focusLeftPane.isEnabled(in: context))
                Button(for: .focusRightPane) { actions.focusPane(.split) } label: {
                    Label(topBottom ? "Focus Bottom Pane" : "Focus Right Pane",
                          systemImage: topBottom ? "rectangle.bottomhalf.filled" : "rectangle.righthalf.filled")
                }
                .keyboardShortcut(shortcut(for: .focusRightPane))
                .disabled(!Action.focusRightPane.isEnabled(in: context))
            }
            CommandGroup(replacing: .help) {
                Button("Developer Documentation…") {
                    if let url = URL(string: "https://agterm.com/docs#agtermctl") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Divider()
                Button("Install Command Line Tool…") { CLIInstaller.run() }
                Button("Install Agent Status Hooks…") { AgentHooksInstaller.run() }
                Button("Install Agent Skill…") { SkillInstaller.run() }
            }
    }

    /// Opens the standard About panel with a clickable agterm.com link and, on release builds where
    /// `GIT_COMMIT` is baked into the bundle, the short commit in the version's parenthetical.
    private func showAboutPanel() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        let website = "https://agterm.com"
        if let url = URL(string: website) {
            options[.credits] = NSAttributedString(string: website, attributes: [
                .link: url,
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            ])
        }
        if let commit = Bundle.main.infoDictionary?["GitCommit"] as? String, !commit.isEmpty, commit != "unknown" {
            options[.version] = commit
        }
        NSApplication.shared.orderFrontStandardAboutPanel(options: options)
    }
}

// AppKit still invokes shortcut equivalents in native editors and auxiliary windows.
private extension Button {
    init(for binding: Action, action: @escaping @MainActor () -> Void, @ViewBuilder label: () -> Label) {
        self.init(action: {
            if KeyboardDispatcher.acceptsMenuEvent(NSApp.currentEvent, for: binding) { action() }
        }, label: label)
    }

    init(for binding: Action, _ title: String, action: @escaping @MainActor () -> Void) where Label == Text {
        self.init(for: binding, action: action) { Text(title) }
    }
}
