import agtermCore
import AppKit
import SwiftUI

/// The custom title-bar row and its label/buttons, split out of `WindowContentView` for the file size limit.
/// Owns the title text (workspace / session / window name, gated by the Interface toggles), the row layout, and the
/// per-session chrome buttons; recent-sessions / attention / dashboard buttons live in their own extensions.
extension WindowContentView {
    /// The window title at the terminal's leading edge, shared with the zoom titlebar. A child view, so its
    /// session-name reads register on its own body and an OSC title tick never invalidates this one (#516).
    var titleLabel: TitlebarLabel {
        titleLabel(of: store.activeSession, in: store, windowID: windowID, mode: toolbarMode, unnamed: "Agterm")
    }

    /// titleLabel is `session`'s title as the window title bar writes it; `unnamed` stands in for a nil session.
    func titleLabel(of session: Session?, in store: AppStore, windowID: WindowInfo.ID?, mode: ToolbarMode, unnamed: String) -> TitlebarLabel {
        TitlebarLabel(session: session, unnamed: unnamed, store: store, library: library, windowID: windowID, toolbarMode: mode,
                      chromeText: chromeText, showsWorkspaceName: shows(.workspaceName),
                      showsSessionName: shows(.sessionName), showsWindowName: shows(.windowName),
                      showsContext: shows(.sessionContext), showsRemoteHost: shows(.remoteHost))
    }

    /// Feeds the OS window title to `WindowAccessor` from its own body, for the same reason as `titleLabel`.
    var windowTitleSync: WindowTitleSync {
        WindowTitleSync(store: store, library: library, windowID: windowID, captureOnExit: captureOnExit,
                        reopenWindow: { actions.openWindow?($0) })
    }

    /// The window chrome above the terminal: the full custom titlebar row, or in hidden mode an invisible ~3px
    /// top drag strip alone (no row; `WindowAppearance.sync` also drops the traffic lights), so the terminal
    /// runs full-bleed while staying movable + double-click-zoomable. Non-private, rendered above the overlays.
    @ViewBuilder var customTitlebar: some View {
        if toolbarMode == .hidden {
            // only the top ~3px loses click-through (the accepted cost), kept thin so it stays clear of the
            // terminal's first row (window-padding-y = 6) whose clicks it would swallow; `WindowControlArea`
            // still supplies the standard title-bar gestures.
            Color.clear
                .frame(height: 3)
                .frame(maxWidth: .infinity)
                // Color.clear is hit-testable in SwiftUI and would swallow the mouseDown before the
                // WindowControlArea behind it, so opt out and let drag/double-click-zoom reach the AppKit view.
                .allowsHitTesting(false)
                .background { WindowControlArea() }
        } else {
            titlebarRow
        }
    }

    /// Custom titlebar row replacing the system toolbar: the sidebar toggle pinned to the sidebar's trailing
    /// edge (by the divider), the title at the terminal's start, and the trailing cluster (recent-sessions /
    /// attention popovers, divider, scratch / split controls, divider, dashboard / quick terminal / custom
    /// commands). Positions track `sidebarWidth`; the left inset clears the system traffic lights.
    private var titlebarRow: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 78).allowsHitTesting(false) // system traffic lights
            if store.sidebarVisible {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    // keep the sidebar-width frame even when the toggle is hidden, so the title still starts
                    // at the terminal's leading edge; the Spacer fills the freed space.
                    if shows(.sidebarToggle) {
                        sidebarToggleButton.labelStyle(.iconOnly)
                    }
                }
                .frame(width: max(40, CGFloat(store.sidebarWidth) - 78))
                Color.clear.frame(width: 11).allowsHitTesting(false) // 1px divider + gap to the title
            } else {
                if shows(.sidebarToggle) {
                    sidebarToggleButton.labelStyle(.iconOnly)
                }
                Spacer().frame(width: 12)
            }
            if shows(.backForward) {
                historyPair.padding(.trailing, 14)
            }
            titleLabel
                // the title text falls through to the drag/zoom layer behind it, so double-click zooms and
                // drag moves the window; the rest of the row is non-hittable spacers plus the buttons.
                .allowsHitTesting(false)
            Spacer(minLength: 12)
            titlebarTrailingActions
        }
        .buttonStyle(.plain)
        // tint the title text and the toolbar buttons with the terminal theme's foreground so the
        // chrome tracks the theme (the cwd subtitle dims itself to 0.6 over this).
        .foregroundStyle(chromeText)
        // the row isn't drawn in hidden mode; imageScale hits the SF Symbols, not the title text.
        .imageScale(toolbarMode == .normal ? .large : .medium)
        .frame(height: titlebarHeight)
        .frame(maxWidth: .infinity)
        // make the header behave like a standard title bar: single-click drag moves the window, double-click
        // runs the user's configured title-bar action (zoom/minimize/none) — a custom titlebar gets no native
        // double-click handling. the layer sits BEHIND the row, so the buttons keep their clicks while the
        // spacers + title text opt out of hit-testing (above) and fall through to it.
        .background { WindowControlArea() }
    }

    /// The title bar's trailing action cluster, each button gated by its Interface toggle: recent-sessions /
    /// snoozed / attention popovers, per-session scratch / split controls, window-overlay dashboard / quick terminal
    /// and the custom-commands popover. A separator sits ONLY where two groups that each still show 2+
    /// buttons meet, so a group reduced to one button flows in unbracketed and an empty group lets its
    /// neighbors meet directly.
    private var titlebarTrailingActions: some View {
        let showRecent = shows(.recentSessions)
        let showSnoozed = shows(.snoozed)
        let showAttention = attentionButtonEnabled // the bell keeps its own separate Notifications setting
        let showScratch = shows(.scratch)
        let showSplit = shows(.split)
        let showOverlayToggle = shows(.overlayToggle)
        let showDashboard = shows(.dashboard)
        let showQuick = shows(.quickTerminal)
        let showCustom = shows(.customCommands)
        let countA = (showRecent ? 1 : 0) + (showSnoozed ? 1 : 0) + (showAttention ? 1 : 0)
        let countB = (showScratch ? 1 : 0) + (showSplit ? 1 : 0) + (showOverlayToggle ? 1 : 0)
        let countC = (showDashboard ? 1 : 0) + (showQuick ? 1 : 0) + (showCustom ? 1 : 0)
        // a separator only between two 2+-button groups (the host-free rule, unit-tested in agtermCore).
        let dividers = InterfaceElement.titlebarGroupDividers(countA: countA, countB: countB, countC: countC)
        return HStack(spacing: 14) {
            if showRecent { recentSessionsButton.labelStyle(.iconOnly) }
            if showSnoozed { snoozedButton.labelStyle(.iconOnly) }
            if showAttention { attentionButton.labelStyle(.iconOnly) }
            if dividers.afterA { titlebarDivider }
            if showScratch { scratchButton.labelStyle(.iconOnly) }
            if showSplit { splitButton.labelStyle(.iconOnly) }
            if showOverlayToggle { overlayToggleButton.labelStyle(.iconOnly) }
            if dividers.afterB { titlebarDivider }
            if showDashboard { dashboardButton.labelStyle(.iconOnly) }
            if showQuick { quickTerminalButton.labelStyle(.iconOnly) }
            if showCustom { customCommandsButton.labelStyle(.iconOnly) }
            if UpdateController.shared.flow.showsIcon(elementShown: shows(.updates)) { updateButton.labelStyle(.iconOnly) }
        }
        .padding(.trailing, 14)
    }

    /// Whether title-bar tooltips may show: an ask's click catcher covers the whole window, title bar included.
    var titlebarTipsShown: Bool { pick.pendingAsk == nil }

    /// The 1px themed separator between two title-bar button groups.
    private var titlebarDivider: some View {
        Rectangle().fill(chromeText.opacity(0.25)).frame(width: 1, height: 16)
    }

    /// Our own sidebar show/hide toggle (the custom split has no system one). Animated collapse.
    private var sidebarToggleButton: some View {
        Button {
            actions.toggleSidebar()
        } label: {
            Label("Toggle Sidebar", systemImage: InterfaceElement.sidebarToggle.symbolName!)
        }
        .toolTip(helpHint("Toggle Sidebar", .toggleSidebar), isShown: titlebarTipsShown)
        .accessibilityIdentifier("sidebar-toggle-button")
    }

    /// Back or Forward through the sessions this window visited. Zoom and the dashboard swap in a bar without it.
    private func historyButton(back: Bool) -> some View {
        let enabled = !pick.modalPending && store.canNavigateHistory(back ? .back : .forward)
        let title = back ? "Back" : "Forward"
        return Button {
            if back { actions.selectSessionBack() } else { actions.selectSessionForward() }
        } label: {
            Label(title, systemImage: back ? "chevron.left" : "chevron.right")
        }
        .buttonStyle(HistoryButtonStyle(tint: chromeText, width: toolbarMode == .normal ? 22 : 20, leading: back))
        .toolTip(helpHint(title, back ? .sessionBack : .sessionForward), isShown: titlebarTipsShown)
        .disabled(!enabled)
        .accessibilityIdentifier(back ? "back-button" : "forward-button")
    }

    /// The Back/Forward pair as one segmented pill, so it reads as a single control rather than two glyphs.
    private var historyPair: some View {
        let height = HistoryButtonStyle.height
        let shape = RoundedRectangle(cornerRadius: HistoryButtonStyle.radius)
        return HStack(spacing: 0) {
            historyButton(back: true)
            Rectangle().fill(chromeText.opacity(0.2)).frame(width: 1, height: height - 6).allowsHitTesting(false)
            historyButton(back: false)
        }
        .labelStyle(.iconOnly)
        .imageScale(.small)
        .background(shape.fill(chromeText.opacity(0.08)).frame(height: height).allowsHitTesting(false))
        .overlay(shape.strokeBorder(chromeText.opacity(0.15), lineWidth: 0.5).frame(height: height)
            .allowsHitTesting(false))
    }

    private var splitButton: some View {
        let isSplit = store.activeSession?.isSplit ?? false
        let hasSplit = store.activeSession?.hasSplit ?? false
        let splitFocused = store.activeSession?.splitFocused ?? false
        let axis = store.activeSession?.splitAxis ?? .leftRight
        let shortcutAction: Action = axis == .topBottom ? .toggleHorizontalSplit : .toggleSplit
        // filled = pane visible, outline = hidden: no split is an empty two-pane outline, a shown split fills
        // both, and a collapsed one fills the visible leading or trailing half on the current axis.
        // `splitFocused` identifies that visible pane. `a11y` mirrors all seven states for XCUITest, which
        // cannot read the symbol name: none, both, both-horizontal, left, right, top, and bottom.
        let symbol: String
        let a11y: String
        if !hasSplit {
            symbol = InterfaceElement.split.symbolName!; a11y = "none"
        } else if isSplit {
            symbol = axis == .topBottom ? "rectangle.split.1x2.fill" : "rectangle.split.2x1.fill"
            a11y = axis == .topBottom ? "both-horizontal" : "both"
        } else if splitFocused {
            symbol = axis == .topBottom ? "rectangle.bottomhalf.filled" : "rectangle.righthalf.filled"
            a11y = axis == .topBottom ? "bottom" : "right"
        } else {
            symbol = axis == .topBottom ? "rectangle.tophalf.filled" : "rectangle.lefthalf.filled"
            a11y = axis == .topBottom ? "top" : "left"
        }
        return Button {
            actions.toggleCurrentSplit()
        } label: {
            Label("Split", systemImage: symbol)
        }
        .toolTip(helpHint(isSplit ? "Hide split" : (hasSplit ? "Show split" : "Split right"), shortcutAction),
                 isShown: titlebarTipsShown)
        .disabled(store.activeSession?.content != .terminal)
        .accessibilityValue(a11y)
        .accessibilityIdentifier("split-toggle")
    }

    /// Toggles the active session's scratch terminal — a third, full-overlay login shell kept alive when
    /// hidden. 2-state glyph (filled while shown): no "hidden but exists" state, since its `exit` clears it.
    private var scratchButton: some View {
        let active = store.activeSession?.scratchActive ?? false
        return Button {
            actions.toggleScratch()
        } label: {
            Label("Scratch", systemImage: active ? "rectangle.inset.filled" : InterfaceElement.scratch.symbolName!)
        }
        .toolTip(helpHint(active ? "Hide scratch terminal" : "Show scratch terminal", .toggleScratch),
                 isShown: titlebarTipsShown)
        .disabled(store.activeSession?.content != .terminal)
        .accessibilityIdentifier("scratch-toggle")
    }

    /// Hides the active session's overlays or shows them again. Always present once enabled in Settings,
    /// disabled with nothing to hide, and slashed while anything is hidden, so a hidden overlay is never out
    /// of sight entirely.
    private var overlayToggleButton: some View {
        let session = store.activeSession
        let slots = session?.hideableOverlaySlots(nil) ?? []
        let anyShown = session?.anyOverlayShown(nil) ?? false
        let anyHidden = !(session?.hiddenOverlayNames.isEmpty ?? true)
        return Button {
            actions.toggleOverlays()
        } label: {
            Label("Overlays", systemImage: anyHidden ? "rectangle.on.rectangle.slash" : InterfaceElement.overlayToggle.symbolName!)
        }
        .toolTip(helpHint(anyShown ? "Hide Overlays" : "Show Overlays", .toggleOverlay), isShown: titlebarTipsShown)
        // this window's own covers, the set `ActionContext.modalActive` holds for the frontmost window
        .disabled(slots.isEmpty || pick.modalPending || terminalZoom.target != nil || dashboard.isOpen)
        .accessibilityLabel(anyShown ? "Hide Overlays" : "Show Overlays")
        .accessibilityValue(anyHidden ? "hidden" : (slots.isEmpty ? "none" : "shown"))
        .accessibilityIdentifier("overlay-toggle")
    }

    /// Toggles the quick terminal: one scratch terminal overlaid at 90% of the window, above the sidebar and
    /// terminal. Clicking it again or the surrounding margin hides it; the shell stays alive until quit.
    private var quickTerminalButton: some View {
        Button {
            actions.toggleQuickTerminal()
        } label: {
            Label("Quick Terminal", systemImage: InterfaceElement.quickTerminal.symbolName!)
        }
        .toolTip(helpHint("Quick Terminal", .quickTerminal), isShown: titlebarTipsShown)
        .disabled(pick.modalPending)
        .accessibilityIdentifier("quick-terminal-toggle")
    }

    private var updateButton: some View {
        Button {
            UpdateController.shared.checkForUpdates()
        } label: {
            Label("Update Available", systemImage: InterfaceElement.updates.symbolName!)
        }
        .foregroundStyle(updateTint)
        // a filled circle reads smaller than the outlined rectangle glyphs beside it
        .font(.system(size: NSFont.systemFontSize * 1.25))
        .toolTip("Update Available", isShown: titlebarTipsShown)
        .disabled(!UpdateController.shared.canCheck)
        .accessibilityIdentifier("update-available")
    }

    private var updateTint: Color {
        let palette = GhosttyApp.shared.terminalPalette
        guard palette.count > 12, let color = NSColor(agtermHex: palette[12]) else { return .blue }
        return Color(nsColor: color)
    }
}

/// The OS window title: the active session's display name, suffixed as "session — window" for a custom
/// (user-set) window name; auto "window N" names are omitted, and "Agterm" when nothing is selected. Always
/// the real name, regardless of the Interface toggles that gate only the on-screen `TitlebarLabel`, so
/// Mission Control and the Window menu stay labelled.
struct WindowTitleSync: View {
    let store: AppStore
    let library: WindowLibrary
    let windowID: WindowInfo.ID
    let captureOnExit: AppDelegate.ExitCapture?
    let reopenWindow: @MainActor (WindowInfo.ID) -> Void

    var body: some View {
        WindowAccessor(titleToken: title, windowID: windowID, library: library, store: store,
                       captureOnExit: captureOnExit, reopenWindow: reopenWindow)
    }

    private var title: String {
        let session = store.activeSession?.displayName ?? "Agterm"
        guard let name = library.customWindowName(for: windowID) else { return session }
        return "\(session) — \(name)"
    }
}

/// Both title-bar lines: the workspace / session / window name, and in normal mode the session's `context` when one is
/// set and shown, else the focused pane's `subtitleDetail`. The Interface toggles are resolved into `Parts`
/// here, so `TitlebarComposition` never sees the settings.
struct TitlebarLabel: View {
    let session: Session?
    let unnamed: String
    let store: AppStore
    let library: WindowLibrary
    let windowID: WindowInfo.ID?
    let toolbarMode: ToolbarMode
    let chromeText: Color
    let showsWorkspaceName: Bool
    let showsSessionName: Bool
    let showsWindowName: Bool
    let showsContext: Bool
    let showsRemoteHost: Bool
    /// handedOver replaces `session` for one this Mac does not hold: its texts as its own host sent them.
    var handedOver: TitlebarComposition.Parts?

    var body: some View {
        let composition = composition
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 0) {
                if !composition.title.isEmpty {
                    Text(composition.title).fontWeight(.semibold)
                        .layoutPriority(1)
                }
                if let host = composition.host {
                    HStack(spacing: 4) {
                        Image(systemName: InterfaceElement.remoteHost.symbolName!)
                            .fixedSize()
                            .accessibilityHidden(true)
                        CappedTextLayout {
                            Text(verbatim: host)
                                .truncationMode(.middle)
                        }
                    }
                    .foregroundStyle(chromeText.opacity(0.6))
                    .padding(.leading, composition.title.isEmpty ? 0 : 6)
                    .layoutPriority(1)
                }
                if !composition.tail.isEmpty {
                    Text(composition.tail).fontWeight(.semibold)
                }
            }
            if !composition.subtitle.isEmpty {
                Text(composition.subtitle)
                    .font(.caption)
                    .foregroundStyle(chromeText.opacity(0.6))
            }
        }
        // a caller-set context can run to 256 bytes, far past the row; tail truncation drops its end rather
        // than letting the label push the trailing button cluster off the bar. the host truncates in the
        // MIDDLE under its own ceiling instead, so an ssh target retains both of its ends.
        .lineLimit(1)
        .truncationMode(.tail)
        // fixed-width slot, so the label's width stays put while an animated title ticks (#516); a zero
        // minimum and the clip let a crowded row squeeze the label instead of shifting the buttons.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    private var composition: TitlebarComposition {
        if var parts = handedOver {
            if !showsWorkspaceName { parts.workspaceName = nil }
            if !showsSessionName { parts.sessionName = nil }
            if !showsWindowName { parts.windowName = nil }
            if !showsContext { parts.context = nil }
            if !showsRemoteHost { parts.remoteHost = nil }
            return TitlebarComposition.compose(parts, mode: toolbarMode)
        }
        // for the window's own title the workspace is looked up from the ACTIVE SESSION, not `currentWorkspaceID`: selecting an
        // empty workspace makes it current while the previous session stays selected, and the title
        // names the session's home.
        let workspace = showsWorkspaceName ? session.flatMap { store.workspace(forSession: $0.id) } : nil
        return TitlebarComposition.compose(
            TitlebarComposition.Parts(
                workspaceName: workspace?.name,
                sessionName: showsSessionName ? (session?.displayName ?? unnamed) : nil,
                windowName: showsWindowName ? windowID.flatMap { library.customWindowName(for: $0) } : nil,
                context: showsContext ? session?.effectiveContext : nil,
                detail: session?.subtitleDetail ?? "",
                remoteHost: showsRemoteHost ? session?.remoteHost : nil
            ),
            mode: toolbarMode
        )
    }
}

/// HistoryButtonStyle draws one half of the Back/Forward pill in the theme's text color, which a plain style
/// would keep at full strength whether disabled or pressed. Its hit area is taller than the drawn half.
private struct HistoryButtonStyle: ButtonStyle {
    static let height: CGFloat = 18
    static let radius: CGFloat = 4
    static let hitHeight: CGFloat = 24
    let tint: Color
    let width: CGFloat
    let leading: Bool

    func makeBody(configuration: Configuration) -> some View {
        HistoryButton(configuration: configuration, tint: tint, width: width, leading: leading)
    }
}

private struct HistoryButton: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    let width: CGFloat
    let leading: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        let radius = HistoryButtonStyle.radius
        let half = UnevenRoundedRectangle(topLeadingRadius: leading ? radius : 0, bottomLeadingRadius: leading ? radius : 0,
                                          bottomTrailingRadius: leading ? 0 : radius, topTrailingRadius: leading ? 0 : radius)
        configuration.label
            .foregroundStyle(tint.opacity(isEnabled ? 1 : 0.35))
            .frame(width: width, height: HistoryButtonStyle.height)
            .background(half.fill(tint.opacity(isEnabled ? (configuration.isPressed ? 0.22 : hovered ? 0.1 : 0) : 0)))
            .frame(height: HistoryButtonStyle.hitHeight)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// Caps a name without expanding a short one or preventing compression.
struct CappedTextLayout: Layout {
    static let ceiling: CGFloat = 240

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? Self.ceiling, Self.ceiling)
        return subviews[0].sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}
