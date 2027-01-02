import agtermCore
import AppKit
import SwiftUI

@MainActor
enum PaneHostIdentity {
    /// Surface slots are observation-ignored, so this tracked read invalidates hosts on pane swap. It does
    /// not cover every replacement; primary promotion is invalidated by its own split lifecycle changes.
    static func token(for slot: TerminalZoomSurface, in session: Session) -> String {
        _ = session.splitFocused
        switch slot {
        case .overlayLeft: return session.leftOverlay?.mountID.uuidString ?? "none"
        case .overlayRight: return session.rightOverlay?.mountID.uuidString ?? "none"
        case .overlayScratch: return session.scratchOverlay?.mountID.uuidString ?? "none"
        default: break
        }
        // a fresh attach replaces the slot's surface with nothing else observed changing
        _ = ZmxLeadBook.shared.attachments
        guard let surface = slot.surface(in: session) else { return "none" }
        return "\(ObjectIdentifier(surface as AnyObject))"
    }
}

/// The deck panes' bounds, carried as SwiftUI anchors rather than as resolved rects. `HSplitView` hosts its
/// arranged subviews across an AppKit bridge that a named coordinate space does not cross: `frame(in:)`
/// inside a split silently returns WINDOW coordinates, which the overlay layer then applies a second time
/// through `.position`. An anchor has no space of its own — the reader resolves it in the reader's — so both
/// the split and the lone-pane shape land in the session detail space `HudPaneFrame` documents.
struct HudPaneAnchors {
    var left: Anchor<CGRect>?
    var right: Anchor<CGRect>?

    mutating func merge(_ other: HudPaneAnchors) {
        if let left = other.left { self.left = left }
        if let right = other.right { self.right = right }
    }

    /// The panes' bounds in `proxy`'s own space.
    func frames(in proxy: GeometryProxy) -> HudPaneFrames {
        HudPaneFrames(left: left.map { HudPaneFrame(proxy[$0]) },
                      right: right.map { HudPaneFrame(proxy[$0]) })
    }
}

struct HudPaneAnchorsPreferenceKey: PreferenceKey {
    static let defaultValue = HudPaneAnchors()

    static func reduce(value: inout HudPaneAnchors, nextValue: () -> HudPaneAnchors) {
        value.merge(nextValue())
    }
}

extension View {
    /// Publishes this pane host's bounds for the session's overlay layer to resolve.
    func hudPaneAnchor(_ pane: OverlayPane) -> some View {
        anchorPreference(key: HudPaneAnchorsPreferenceKey.self, value: .bounds) { anchor in
            pane == .left ? HudPaneAnchors(left: anchor) : HudPaneAnchors(right: anchor)
        }
    }
}

/// `WindowContentView`'s detail deck: every session's terminal content — panes, split, scratch, and both
/// overlay kinds — plus the inactive-pane mute.
extension WindowContentView {
    /// A DECK of EVERY session's terminal, all mounted so each spawns its shell at startup, only the selected
    /// one visible + hit-testable. Switching is a visibility flip; a re-host would invalidate the Metal
    /// drawable and flicker.
    @ViewBuilder var detailPane: some View {
        let sessions = store.workspaces.flatMap(\.sessions)
        TerminalDeck {
            if store.activeSession == nil {
                if store.allSessionsSnoozeHidden {
                    allSnoozedNote
                } else {
                    Text("No session selected")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(sessions, id: \.id) { session in
                let isActive = session.id == store.selectedSessionID
                sessionDetail(session, isActive: isActive)
                    .opacity(isActive ? 1 : 0)
                    .allowsHitTesting(isActive)
            }
        }
    }

    /// One session's terminal content: the primary pane, an axis-aware split, or the
    /// maximized hidden-split pane, plus any overlay. `isActive` gates which pane auto-grabs focus — the
    /// visible deck entry, and within a split the focused pane.
    ///
    /// CONSTANT SHAPE, the rule the rest of this file defers to: no per-session state may add or remove a
    /// child or a modifier above an arranged subview, or AppKit re-hosts the `NSSplitView` — which
    /// re-lays-out, normalizes the divider away from the stored ratio, and overruns into the titlebar. The
    /// boundary is the arranged subview: INSIDE one, a constant-shape ZStack may swap children and vary
    /// modifier values freely; above one even a value flip is suspect, hence `.allowsHitTesting` below.
    /// For the same reason zoom swaps only its own slot to a placeholder (an NSView lives in one host at
    /// a time) rather than unmounting the entry, so a control-opened split/scratch/overlay keeps running
    /// behind it.
    @ViewBuilder private func sessionDetail(_ session: Session, isActive: Bool) -> some View {
        // a FULL overlay (no size) hides the panes and draws translucent; a FLOATING one leaves them VISIBLE
        // under a smaller opaque framed panel. Either way the pane(s) stay non-interactive while one is up.
        let fullOverlay = session.fullOverlayVisible
        // while zoomed OR the dashboard is open (mutually exclusive) the deck stays mounted only to realize
        // surfaces: no focus, no drag targets, no focusable controls behind the full-window modal layer.
        let deckInteractive = terminalZoom.target == nil && !dashboard.isOpen
        // the scratch is full-coverage too, so it hides the panes like a FULL overlay does. False for a
        // FLOATING overlay, whose opening must leave the shape alone.
        let hideForOverlay = fullOverlay || session.scratchActive
        // on-screen = selected, not hidden by a full overlay/scratch, not covered by the quick terminal.
        // Shared by BOTH split panes (unlike focus-gated `isActive`), it gates drag-type (un)registration and
        // mouse-cursor tracking (the `deckVisible` note in libghostty.md). Without the quick-terminal term a
        // covered pane races it for the cursor and fans mouse-motion into the covered TUI (issue #225).
        let visible = deckInteractive && isActive && !hideForOverlay && !quickTerminal.holdsKey
        // the renderer gate drops `visible`'s quick-terminal term: `holdsKey` is focus ownership, not
        // visibility — the inset panel leaves the panes on screen (other windows and displays included),
        // so occluding on it would freeze panes the user is looking at.
        let onScreen = deckInteractive && isActive && !hideForOverlay
        // focus gate: a visible quick terminal OWNS first responder, so no deck surface may be `isActive`
        // behind it — `updateNSView` would grab focus and send keystrokes to a covered session. Every
        // automatic reselection (`reselectIfSelectionHidden`, auto-follow) reaches this, not just a click.
        let focusable = deckInteractive && isActive && !quickTerminal.holdsKey
        let gates = DeckPaneGates(focusable: focusable, overlaid: DeckPaneGates.coverActive(session),
                                  visible: visible, onScreen: onScreen)
        ZStack {
            // the pane(s) stay MOUNTED while an overlay is up so their shells stay alive; a FULL overlay
            // hides them (opacity 0) so its translucency reveals the window backing, not the session.
            Group {
                if session.isSplit {
                    shownSplit(session, gates: gates, deckInteractive: deckInteractive)
                } else if session.focusedPane == .right {
                    // a focused hidden split may have no surface yet, and only this mount realizes it
                    ZStack {
                        unrealizedPrimaryBehindSplit(session)
                        deckPane(session, pane: .right, focused: true, gates: gates)
                    }
                } else {
                    ZStack {
                        unrealizedSplitBehindPrimary(session)
                        deckPane(session, pane: .left, focused: true, gates: gates)
                    }
                }
            }
            .opacity(hideForOverlay ? 0 : 1)
            // gate on `hideForOverlay`, NOT `session.overlayActive`: a floating overlay opening must not
            // change this modifier (constant shape). Floating leaves the panes hit-testable;
            // `overlayPanel`'s transparent catcher absorbs the clicks around it.
            .allowsHitTesting(deckInteractive && !hideForOverlay)
            // the scratch renders above the hidden pane(s) and below the overlay preference layer. It hides
            // under a FULL overlay like they do: under window translucency
            // every surface background renders fully transparent, so a visible scratch would show THROUGH it.
            // A FLOATING panel's opaque backing needs no such hiding.
            if session.scratchActive { scratchLayer(session, isActive: isActive, focusable: focusable, deckInteractive: deckInteractive) }
        }
        .overlayPreferenceValue(HudPaneAnchorsPreferenceKey.self) { anchors in
            ZStack {
                overlayPanel(session: session, isActive: focusable,
                             onScreen: deckInteractive && isActive, paneAnchors: anchors)
                GeometryReader { geo in
                    SessionAskOverlay(session: session, store: store, actions: actions, windowID: windowID,
                                      detailFrame: CGRect(origin: .zero, size: geo.size), paneFrames: anchors.frames(in: geo),
                                      font: askFont, foreground: chromeText, background: terminalColor)
                }
                .allowsHitTesting(session.askPending != nil && !session.askPresentedRemotely && deckInteractive && isActive)
            }
        }
        .transformAnchorPreference(key: AskAnchorPreferenceKey.self, value: .bounds) { value, anchor in
            if isActive {
                value.sessionID = session.id
                value.container = anchor
            } else {
                value = AskAnchorPreferences()
            }
        }
        // when what owns the keyboard changes (a program or page closing, hiding or showing, here or on the
        // focused pane) hand first responder to the new topmost surface via `topmostSurface`, never a pane
        // hidden under the scratch. One makeFirstResponder loses the race with the overlay's teardown/re-host,
        // so drive the bounded retry the split-collapse survivor uses. Only the visible session reclaims focus:
        // the quick terminal owns it while it covers the window, and its own hide re-grabs the cover.
        //
        // Keyed on `visibleCover`, not the slots: a HUD, a hidden overlay closing, or the other pane's overlay
        // toggling (unless it keeps the session cover out of sight) changes nothing the user types into, and
        // `retryReparentFocus` would yank focus out of an open ⌘F search field or an in-progress sidebar
        // rename for ~0.36s.
        .onChange(of: session.visibleCover) { _, cover in
            guard deckInteractive, isActive, !quickTerminal.holdsKey else { return }
            // a covered pane that closes, or a split that arrives from another Mac, takes the cover away while the user
            // may be typing in Find or a sidebar rename
            if cover == nil, actions.textFieldHasKeyboard(session) { return }
            HtmlOverlayRegistry.shared.refocus(session)
        }
        // the scratch needs the same retry on SHOW too: its surface is kept alive across hides, so a re-show
        // remounts it and `autoFocus`'s one-shot latch won't re-fire.
        .onChange(of: session.scratchActive) { _, _ in
            guard deckInteractive, isActive, !quickTerminal.holdsKey else { return }
            HtmlOverlayRegistry.shared.refocus(session)
        }
        // the deck is the authority on which panes it lays out, so it also retires a pane overlay whose pane
        // stopped being laid out before its surface ever realized — `AppStore.toggleSplit` covers show/hide,
        // this covers every other writer of `splitFocused` (`session.focus`, a pane click, the dashboard).
        // `dropUnrealizedPaneOverlays` spares a slot terminal zoom claims, so a zoom exit is the other moment
        // the last host can disappear: re-run it there too, else un-zooming a never-mounted target strands it.
        .onChange(of: session.renderedPanes) { _, _ in store.dropUnrealizedPaneOverlays(of: session) }
        .onChange(of: terminalZoom.target) { _, _ in store.dropUnrealizedPaneOverlays(of: session) }
    }

    /// The shown scratch and the overlay over it. Its gates are its own: the split's `overlaid` is true under any scratch,
    /// while only a session-wide cover takes the keys from this one.
    @ViewBuilder private func scratchLayer(_ session: Session, isActive: Bool, focusable: Bool,
                                           deckInteractive: Bool) -> some View {
        let fullOverlay = session.fullOverlayVisible
        let onScreen = deckInteractive && isActive && !fullOverlay
        // `visible` keeps drops to an on-screen scratch
        let gates = DeckPaneGates(focusable: focusable, overlaid: session.coverOverlayVisible,
                                  visible: onScreen && !quickTerminal.holdsKey, onScreen: onScreen)
        let covered = session.paneOverlayVisible(.scratch)
        ZStack {
            if deckHostsSurface(session: session, surface: .scratch) {
                TerminalView(session: session, surfaceKeyPath: \.scratchSurface, makeSurface: makeScratchSurface,
                             isActive: gates.focusable && !gates.overlaid && !covered,
                             deckVisible: gates.visible && !covered,
                             onScreen: gates.onScreen && !covered)
                    .modifier(PaneOverlayCover(covered: covered))
                    .id("\(session.id.uuidString)-scratch-\(session.scratchGeneration)")
                PaneLeadCover(session: session, pane: .scratch, background: terminalColor, foreground: chromeText, hidden: covered)
            }
            paneOverlayPanel(session: session, pane: .scratch, focused: true, gates: gates)
        }
        .opacity(fullOverlay ? 0 : 1)
        .allowsHitTesting(!fullOverlay)
        .zIndex(1)
    }

    /// The terminal hosts keep their pane roles and surface identity when the split axis changes. Only the
    /// AppKit split container is replaced, transposing the existing primary/split pair in place.
    @ViewBuilder private func shownSplit(_ session: Session, gates: DeckPaneGates,
                                         deckInteractive: Bool) -> some View {
        if session.splitAxis == .topBottom {
            VSplitView {
                splitPrimaryPane(session, gates: gates, deckInteractive: deckInteractive)
                deckPane(session, pane: .right, focused: session.splitFocused, gates: gates)
            }
            .id("\(session.id.uuidString)-vsplit")
        } else {
            HSplitView {
                splitPrimaryPane(session, gates: gates, deckInteractive: deckInteractive)
                deckPane(session, pane: .right, focused: session.splitFocused, gates: gates)
            }
            .id("\(session.id.uuidString)-hsplit")
        }
    }

    @ViewBuilder private func unrealizedSplitBehindPrimary(_ session: Session) -> some View {
        if let split = session.hiddenSplitToStart, split == session.splitPaneIdentity, session.splitSurface?.isRealized != true,
           deckHostsSurface(session: session, surface: .split) {
            DeckPaneInset {
                TerminalView(session: session, surfaceKeyPath: \.splitSurface, makeSurface: makeSplitSurface,
                             isActive: false, deckVisible: false, viewOnly: true, onScreen: false)
                    .id("\(session.id.uuidString)-split")
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
    }

    // mounted unseen so the launch pacer moves past an unrealized primary while its hidden split is shown
    @ViewBuilder private func unrealizedPrimaryBehindSplit(_ session: Session) -> some View {
        if session.content == .terminal, session.surface?.isRealized != true,
           deckHostsSurface(session: session, surface: .primary) {
            DeckPaneInset {
                TerminalView(session: session, surfaceKeyPath: \.surface, makeSurface: makeSurface,
                             isActive: false, deckVisible: false, viewOnly: true, onScreen: false)
                    .id(primarySurfaceID(session))
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
    }

    /// The ratio probe belongs to the stable primary pane wrapper, never a third arranged subview.
    private func splitPrimaryPane(_ session: Session, gates: DeckPaneGates,
                                  deckInteractive: Bool) -> some View {
        deckPane(session, pane: .left, focused: !session.splitFocused, gates: gates)
            .background {
                SplitRatioAccessor(session: session, titlebarHeight: titlebarHeight,
                                   dividerColor: splitDividerColor, suspended: !deckInteractive,
                                   deckVisible: gates.visible && !gates.overlaid,
                                   onPersist: { store.save() })
            }
    }

    /// ONE pane of a session's deck entry: its terminal — or the `Color.clear` placeholder while zoom or the
    /// dashboard hosts that surface — under the always-present `paneOverlayPanel` sibling, in the
    /// constant-shape ZStack `sessionDetail` requires. This is the arranged subview of a shown split, so the
    /// `.background` probe and any per-session chrome go INSIDE here or on the result, never on a wrapper.
    ///
    /// `focused` is this pane's share of split focus: the unfocused side of a SHOWN split, else true, since a
    /// pane alone on screen always has it. It gates auto-focus for both the pane and its overlay — one
    /// opening on the other pane must not pull focus off the live one — and doubles as the `paneDim` mute,
    /// which therefore renders only on the unfocused pane of a shown split.
    @ViewBuilder private func deckPane(_ session: Session, pane: OverlayPane, focused: Bool,
                                       gates: DeckPaneGates) -> some View {
        let publishesAskAnchor = store.selectedSessionID == session.id
        // a pane hidden under its OWN overlay is not on screen: it registers no drag types and sets no mouse
        // cursor (the `deckVisible` note in libghostty.md, issue #225 class), and never takes first responder.
        let covered = session.paneOverlayVisible(pane)
        let slot: ReferenceWritableKeyPath<Session, (any TerminalSurface)?> =
            pane == .left ? \.surface : \.splitSurface
        // the primary carries `primarySurfaceHostRevision`, which a swap bumps and lazy creation deliberately
        // does not, so appending the occupant token there would remount every pane on first realization for
        // nothing (`SessionTests.lazy creation must not force a second mount`). The split slot has no such
        // revision, so its id needs the token to change when the occupants exchange.
        let hostPrefix = pane == .left ? primarySurfaceID(session) : "\(session.id.uuidString)-split"
        DeckPaneInset {
            ZStack {
                // a page companion has no terminal: its full page panel paints over this empty slot
                if session.content == .terminal, deckHostsSurface(session: session, surface: pane.paneZoomSurface) {
                    TerminalView(session: session, surfaceKeyPath: slot,
                                 makeSurface: pane == .left ? makeSurface : makeSplitSurface,
                                 isActive: gates.focusable && focused && !gates.overlaid && !covered,
                                 deckVisible: gates.visible && !covered,
                                 onScreen: gates.onScreen && !covered)
                        .overlay { paneDim(!focused, session: session,
                                           color: washColor(hex: session.washColorHex(for: pane == .left ? .left : .right))) }
                        .modifier(PaneOverlayCover(covered: covered))
                        .id(pane == .left ? hostPrefix
                            : "\(hostPrefix)-\(PaneHostIdentity.token(for: pane.paneZoomSurface, in: session))")
                } else {
                    Color.clear
                        .id("\(session.id.uuidString)-\(pane == .left ? "primary" : "split")-placeholder")
                }
                PaneLeadCover(session: session, pane: pane == .left ? .left : .right, background: terminalColor,
                              foreground: chromeText, hidden: covered)
                paneOverlayPanel(session: session, pane: pane, focused: focused, gates: gates)
            }
            .hudPaneAnchor(pane)
            .anchorPreference(key: AskAnchorPreferenceKey.self, value: .bounds) { anchor in
                publishesAskAnchor
                    ? AskAnchorPreferences(sessionID: session.id, panes: [pane: anchor])
                    : AskAnchorPreferences()
            }
        }
    }

    /// The native HUD and program overlays share this placement layer. Keep its structure stable
    /// so resizing a program overlay leaves the terminal view attached to its Metal drawable.
    @ViewBuilder private func overlayPanel(session: Session, isActive: Bool, onScreen: Bool,
                                           paneAnchors: HudPaneAnchors) -> some View {
        let style = OverlayPanelStyle.resolve(session)
        // a HUD is passive: it neither takes first responder nor absorbs the clicks around it, so the panel
        // stays inert as a whole and the session underneath keeps both. A hidden program or page is inert the
        // same way while its host stays mounted, so it keeps running and comes back without a re-host.
        let shown = session.sessionSlotShown
        let live = isActive && style.interactive && shown
        // a pane ask in a shown split can leave part of a session-wide page in use
        let askCoversPage = session.askCoversAnyPane && (!session.isSplit || session.askTargetPane == nil)
        GeometryReader { geo in
            let detailFrame = CGRect(origin: .zero, size: geo.size)
            let paneFrames = paneAnchors.frames(in: geo)
            let paneFrame = session.hudTargetPane.flatMap { paneFrames[$0] }.map { CGRect($0) }
            let scopedHudVisible = OverlayPanelStyle.hudCanMount(
                paneIdentity: session.hudPaneIdentity, paneFrameAvailable: paneFrame != nil
            )
            let layoutFrame = session.hudActive ? (paneFrame ?? detailFrame) : detailFrame
            let panelFrame = style.panelFrame(in: layoutFrame)
            ZStack {
                if session.overlayActive, !session.hudActive || scopedHudVisible,
                   deckHostsSurface(session: session, surface: .overlay) {
                    // absorbs clicks AROUND a floating panel so they can't reach the hit-testable panes and
                    // steal the overlay's first responder (the full variant hides the panes anyway), and
                    // carries the backdrop mute: a floating panel leaves the session live behind it, so the
                    // same wash `paneDim` puts on an inactive split pane marks it inactive here. Full stays
                    // clear — its panes are already hidden, and a wash would tint the window backing.
                    ZStack {
                        if style.backdrop { backdropWash(session, paneFrames: paneFrames) }
                        Color.clear.contentShape(Rectangle())
                    }
                    Group {
                        if let spec = session.effectiveHudSpec, session.hudActive {
                            DesktopHudPanel(spec: spec, appearance: HudAppearance.forSession(session),
                                            foreground: chromeText, background: terminalColor,
                                            visible: onScreen && shown)
                        } else if let page = session.htmlOverlay, session.htmlOverlayActive {
                            HtmlOverlayView(store: store, session: session, overlay: page,
                                            backgroundColor: session.overlayBackgroundColor, isActive: live,
                                            visible: live, floatsOverPanes: style.framed,
                                            uncovered: live && !chromeCovered && !askCoversPage, asked: session.askCoversAnyPane,
                                            hideShown: shows(.overlayToggle) && session.content == .terminal,
                                            onClose: session.content == .page ? { actions.closeSession(session.id, in: store) } : nil,
                                            foreground: chromeText, background: terminalColor)
                        } else if let panel = session.sessionPanel {
                            sessionPanel(panel, over: session, live: live, onScreen: onScreen && shown)
                        } else {
                            TerminalView(session: session, surfaceKeyPath: \.overlaySurface,
                                         makeSurface: { makeOverlaySurface($0, nil) },
                                         isActive: live, deckVisible: live, viewOnly: !style.interactive,
                                         onScreen: onScreen && shown)
                        }
                    }
                        .frame(width: panelFrame.width, height: panelFrame.height)
                        // floating = opaque backing + frame + shadow so it reads as a distinct window over the
                        // still-visible session; full = translucent and chromeless (libghostty draws only the
                        // terminal, so the window backing shows through); a HUD keeps the backing but drops
                        // the shadow for a stronger border, so it reads as part of the terminal. The CHAIN is
                        // constant across all three, only the parameters change.
                        .background(style.framed ? terminalColor : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: style.cornerRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: style.cornerRadius)
                                .strokeBorder(Color.white.opacity(style.borderOpacity), lineWidth: 1)
                        )
                        .shadow(radius: style.shadowRadius)
                        .position(x: panelFrame.midX, y: panelFrame.midY)
                        // a replacement (HUD→HUD, HUD→program) keeps `overlayActive` true across the swap, so
                        // without the generation SwiftUI reuses the host: `makeNSView` never re-runs and
                        // `updateNSView` hits a torn-down view with `overlaySurface` nil.
                        .id("\(session.id.uuidString)-overlay-\(session.overlaySlotGeneration)")
                }
            }
            .overlayPreferenceValue(LinkHoverModelKey.self) { model in
                if let model {
                    LinkHoverLabel(model: model)
                        .frame(width: layoutFrame.width, height: layoutFrame.height, alignment: .bottomLeading)
                        .position(x: layoutFrame.midX, y: layoutFrame.midY)
                }
            }
            .opacity(shown ? 1 : 0)
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear { cachePaneFrames(paneFrames, for: session) }
            .onChange(of: paneFrames) { _, value in cachePaneFrames(value, for: session) }
            // declared before the HUD's own trigger below, so a remeasure it starts reads these bounds
            .onChange(of: geo.size, initial: true) { _, size in
                cachePaneFrames(HudPaneFrames(detail: HudPaneFrame(x: 0, y: 0, width: size.width,
                                                                   height: size.height)), for: session)
            }
            // the bounds the panel is laid out in, not the panel: its height is fixed in points, so a pane
            // that only grows taller leaves the panel's size alone and would never fire.
            .onChange(of: session.hudActive ? layoutFrame.size : .zero, initial: true) { _, _ in
                session.onHudGeometryChange?()
            }
        }
        // with no overlay up this is an empty full-frame GeometryReader; keep it inert so it never
        // intercepts clicks meant for the pane(s).
        .allowsHitTesting(live && session.overlayActive && deckHostsSurface(session: session, surface: .overlay))
    }

    /// backdropWash paints `Session.backdropWashRegions` opaque and fades the flattened group once, so a pane
    /// region over the default never mutes that pane twice.
    private func backdropWash(_ session: Session, paneFrames: HudPaneFrames) -> some View {
        ZStack {
            ForEach(Array(session.backdropWashRegions(paneFrames: paneFrames).enumerated()), id: \.offset) { _, region in
                if let frame = region.frame.map(CGRect.init) {
                    washColor(hex: region.colorHex).frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                } else {
                    washColor(hex: region.colorHex)
                }
            }
        }
        .compositingGroup()
        .opacity(muteWashOpacity)
        .allowsHitTesting(false)
    }

    private func cachePaneFrames(_ frames: HudPaneFrames, for session: Session) {
        var cached = session.hudPaneFrames
        cached.merge(frames)
        if cached != session.hudPaneFrames { session.hudPaneFrames = cached }
    }

    /// ONE pane's overlay, the scratch's included, always FULL-PANE (no size percent, no framed chrome — a floating variant
    /// exists only at session scope). An ALWAYS-PRESENT sibling INSIDE that pane's ZStack, content gated in
    /// the GeometryReader, under the constant-shape rule `sessionDetail` states.
    ///
    /// The focus/visibility split comes from `gates` plus `focused`: an overlay on the unfocused pane stays
    /// visible and clickable — clicking it moves focus through the surface's own `onFocusChange` — without
    /// grabbing focus on open. It therefore carries `focused`'s `paneDim` too: the overlay replaces the pane
    /// the wash would have marked, so without it the unfocused side of a split reads as live.
    @ViewBuilder private func paneOverlayPanel(session: Session, pane: OverlayPane, focused: Bool,
                                               gates: DeckPaneGates) -> some View {
        let shown = session.paneOverlayVisible(pane)
        let isActive = gates.focusable && !gates.overlaid && focused && shown
        let deckVisible = gates.visible && shown
        let active = session.paneOverlay(pane) != nil
            && deckHostsSurface(session: session, surface: pane.zoomSurface)
        GeometryReader { geo in
            ZStack {
                if active, let page = session.paneOverlay(pane)?.html {
                    // keyed on the page, so a swap or promotion moves its web view instead of reusing a host
                    HtmlOverlayView(store: store, session: session, overlay: page,
                                    backgroundColor: session.paneOverlay(pane)?.backgroundColor, isActive: isActive,
                                    visible: deckVisible,
                                    uncovered: deckVisible && !gates.overlaid && !chromeCovered && !session.askCovers(pane),
                                    asked: session.askCovers(pane),
                                    hideShown: shows(.overlayToggle), foreground: chromeText, background: terminalColor)
                        .overlay { paneDim(!focused, session: session, color: overlayWashColor(session, pane: pane)) }
                        .id("\(session.id.uuidString)-html-\(page.id.uuidString)")
                } else if active, let mount = PaneOverlayMount(pane, in: session) {
                    // chromeless and translucent like the full session overlay: libghostty draws only the
                    // terminal, and the pane below is hidden so the window backing shows through.
                    TerminalView(session: session, surfaceKeyPath: pane.surfaceSlot,
                                 makeSurface: { makeOverlaySurface($0, mount) }, paneOverlay: mount,
                                 isActive: isActive, deckVisible: deckVisible, onScreen: gates.onScreen && shown)
                        .overlay { paneDim(!focused, session: session, color: overlayWashColor(session, pane: pane)) }
                        .id("\(session.id.uuidString)-overlay-\(pane.rawValue)-\(PaneHostIdentity.token(for: pane.zoomSurface, in: session))")
                }
            }
            .opacity(shown ? 1 : 0)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        // inert while empty or hidden, like `overlayPanel`.
        .allowsHitTesting(deckVisible && active)
    }

    /// Mutes the inactive split pane — or the overlay covering it — by fading its TEXT without darkening the
    /// background: a translucent wash of the terminal background, so background pixels blend bg→bg and text
    /// pixels text→bg. Strength 0 renders nothing; clicks pass through, so it stays focusable. Suppressed
    /// while a floating panel washes the whole backdrop, which already covers this pane — the two would
    /// stack to a stronger mute here than on the pane beside it. `color` is the background the dimmed
    /// surface itself renders.
    @ViewBuilder private func paneDim(_ dimmed: Bool, session: Session, color: Color) -> some View {
        if dimmed, muteWashOpacity > 0, !backdropWashActive(session: session) {
            color.opacity(muteWashOpacity).allowsHitTesting(false)
        }
    }

    /// The blend target for a PANE OVERLAY's wash: its own `--background-color` when it set one, else the
    /// theme. An overlay surface is sessionless and never inherits the session's background — only the
    /// scratch does, through `watermarkSession` — so the pane's color would blend bg→OTHER-bg and shift
    /// the background instead of fading the text. Gated on the renderer's own hex predicate, so the wash
    /// tracks exactly what `applyOverlayBackgroundColor` painted rather than a value it rejected.
    private func overlayWashColor(_ session: Session, pane: OverlayPane) -> Color {
        guard let hex = session.paneOverlay(pane)?.backgroundColor, WatermarkConfig.isValidColorHex(hex),
              let nsColor = NSColor(agtermHex: hex) else { return terminalColor }
        return Color(nsColor: nsColor)
    }

    /// Whether a floating panel is washing the whole backdrop of this session's detail pane. Reads the same
    /// `backdrop` flag `overlayPanel` paints from, so the wash and its `paneDim` suppression cannot disagree
    /// about a HUD, which paints none. The quick terminal is NOT a term: it is a separate window now, with no
    /// in-window margin to wash, so counting it would suppress `paneDim` in every open window and put nothing
    /// in its place — split focus would stop reading behind the panel.
    private func backdropWashActive(session: Session) -> Bool {
        OverlayPanelStyle.resolve(session).backdrop
    }
}

/// The three deck-wide gates every pane of one session's entry renders under, computed once per entry:
/// `focusable` (may take first responder at all), `overlaid` (a session-wide cover is up), and `visible`
/// (this entry is the on-screen one). `deckPane` ANDs its own pane terms into them.
struct DeckPaneGates {
    let focusable: Bool
    let overlaid: Bool
    let visible: Bool
    /// `visible` without the quick-terminal focus term: what actually paints, for `deckOnScreen`.
    let onScreen: Bool

    /// Whether a session-wide cover is up: a caller's PROGRAM or page in the overlay slot, or the scratch. A HUD is
    /// exempt — it is a message, not a program, and the session under it must keep first responder and stay
    /// clickable, which is the whole difference between the two occupants of that slot.
    @MainActor static func coverActive(_ session: Session) -> Bool {
        session.coverOverlayVisible || session.scratchActive
    }
}

/// Every per-occupant parameter `overlayPanel` renders one session's overlay slot with — geometry, chrome,
/// backdrop, and interactivity — resolved from whether the slot holds a HUD, a floating program overlay, or
/// a full one. A value type so the deck flips PARAMETERS only and the modifier chain stays constant, per the
/// rule `sessionDetail` states.
struct OverlayPanelStyle: Equatable {
    /// pane fraction the panel occupies horizontally; 1 for a full overlay.
    let widthFraction: CGFloat
    /// pane fraction the panel occupies vertically. A program overlay takes the same value on both axes —
    /// it is a terminal, and a square-ish region is what it wants — while a HUD measures this one from its
    /// message alone, so a two-line panel is two lines tall however wide it had to be.
    let heightFraction: CGFloat
    /// a HUD's height in points, which wins over `heightFraction` when set: a fraction of the pane grows
    /// the panel with the window while its text stays the same size.
    var heightPoints: CGFloat?
    /// a floating program or page sized in points on some axis, laid out by `OverlayPointSize.panelSize`, the
    /// math the tree's read-back uses; nil leaves both fractions in charge.
    var pointSizing: PointSizing?
    /// pane fraction held clear at an edge the panel is anchored to; 0 for a sticky HUD.
    var edgeMargin = CGFloat(HudPosition.edgeMarginPercent) / 100
    /// opaque backing: both framed variants, never the chromeless full overlay.
    let framed: Bool
    let cornerRadius: CGFloat
    let borderOpacity: Double
    let shadowRadius: CGFloat
    /// whether the margin around the panel washes the session behind it and counts as a backdrop mute.
    let backdrop: Bool
    /// whether the panel takes clicks and first responder at all.
    let interactive: Bool
    /// which of the pane's nine anchors the panel sits on, read on both axes; program overlays are always
    /// centered.
    let position: HudPosition

    /// The floating program overlay's chrome: a window hovering over the session, so a wide radius and a
    /// shadow carry the separation and the border only edges it.
    private static let floatingCornerRadius: CGFloat = 12
    private static let floatingBorderOpacity = 0.18
    private static let floatingShadowRadius: CGFloat = 24

    /// A HUD keeps the opaque backing but drops the shadow for a stronger border and a tighter radius:
    /// neither a shadow nor a backdrop wash separates it from the text behind, so the border does that work
    /// alone and the panel reads as part of the terminal rather than a window hovering over it.
    private static let hudCornerRadius = CGFloat(HudLayout.cornerRadius)
    private static let hudBorderOpacity = HudLayout.borderOpacity

    @MainActor static func resolve(_ session: Session) -> OverlayPanelStyle {
        let fraction = session.overlaySizePercent.map { CGFloat($0) / 100 } ?? 1
        guard session.hudActive else {
            // the full overlay is chromeless: no radius, no border, no shadow.
            let floating = session.overlaySizePercent != nil
            var style = OverlayPanelStyle(widthFraction: fraction, heightFraction: fraction, framed: floating,
                                          cornerRadius: floating ? floatingCornerRadius : 0,
                                          borderOpacity: floating ? floatingBorderOpacity : 0,
                                          shadowRadius: floating ? floatingShadowRadius : 0,
                                          backdrop: floating && session.sessionSlotShown, interactive: true,
                                          position: .center)
            if let percent = session.overlaySizePercent, !session.overlayPoints.isEmpty {
                style.pointSizing = PointSizing(sizePercent: percent, points: session.overlayPoints,
                                                chrome: session.overlayChrome)
            }
            return style
        }
        // a HUD with no measured height has not been through `openHud` yet; falling back to the width would
        // put the square back for exactly the frame that would be seen first.
        let height = session.hudHeightPercent.map { CGFloat($0) / 100 }
            ?? CGFloat(HudLayout.minSizePercent) / 100
        // a frameless HUD keeps `framed` for the opaque backing and only loses the border and the rounding
        let frame = session.hudSpec?.frame ?? true
        var style = OverlayPanelStyle(widthFraction: fraction, heightFraction: height, framed: true,
                                      cornerRadius: frame ? hudCornerRadius : 0,
                                      borderOpacity: frame ? hudBorderOpacity : 0,
                                      shadowRadius: 0, backdrop: false, interactive: false,
                                      position: session.hudSpec?.position ?? .center)
        style.heightPoints = session.hudHeightPoints.map { CGFloat($0) }
        if session.hudSpec?.sticky == true { style.edgeMargin = 0 }
        return style
    }

    /// A session-wide HUD needs no pane frame; a scoped HUD mounts only while its target pane is laid out.
    static func hudCanMount(paneIdentity: UUID?, paneFrameAvailable: Bool) -> Bool {
        paneIdentity == nil || paneFrameAvailable
    }

    /// The panel's offset from the pane's center, positive downward. A `top`/`bottom` anchor holds
    /// `edgeMargin` of the pane clear at that edge, none for a sticky panel. It is the HEIGHT that decides
    /// how far the panel can travel, and every height a HUD can reach fits that margin — `HudLayout.heightPoints`
    /// caps it at `maxSizePercent`, where two margins exactly fill the rest — so `max(0,` is defensive only,
    /// for a panel no supported path can produce. A message-sized panel leaves most of the pane free, so the
    /// edge anchors reach the edge instead of barely clearing center.
    func verticalOffset(paneHeight: CGFloat) -> CGFloat {
        offset(along: paneHeight, fraction: panelHeight(paneHeight: paneHeight) / max(paneHeight, 1),
               band: position.verticalBand)
    }

    func panelHeight(paneHeight: CGFloat) -> CGFloat {
        if let pointSizing { return pointSizing.size(in: CGSize(width: 1, height: paneHeight)).height }
        return heightPoints ?? paneHeight * heightFraction
    }

    func panelWidth(paneWidth: CGFloat) -> CGFloat {
        guard let pointSizing else { return paneWidth * widthFraction }
        return pointSizing.size(in: CGSize(width: paneWidth, height: 1)).width
    }

    /// The same math across the pane's WIDTH, positive rightward, off the anchor's column. The margin always
    /// fits here too: `HudLayout.clampSizePercent(_:for:)` bounds every width, the caller's `--size-percent`
    /// included, at the `maxSizePercent` two margins fill the rest of, and past it only for a sticky panel,
    /// which holds no margin.
    func horizontalOffset(paneWidth: CGFloat) -> CGFloat {
        offset(along: paneWidth, fraction: panelWidth(paneWidth: paneWidth) / max(paneWidth, 1),
               band: position.horizontalBand)
    }

    /// Applies the panel's size and anchor inside one session or pane bounds rect.
    func panelFrame(in pane: CGRect) -> CGRect {
        let size = CGSize(width: panelWidth(paneWidth: pane.width), height: panelHeight(paneHeight: pane.height))
        let center = CGPoint(x: pane.midX + horizontalOffset(paneWidth: pane.width),
                             y: pane.midY + verticalOffset(paneHeight: pane.height))
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: size.width, height: size.height)
    }

    struct PointSizing: Equatable {
        let sizePercent: Int
        let points: OverlayPointSize
        let chrome: Double

        func size(in bounds: CGSize) -> CGSize {
            let size = OverlayPointSize.panelSize(in: (Double(bounds.width), Double(bounds.height)),
                                                  sizePercent: sizePercent, points: points, chrome: chrome)
            return CGSize(width: size.width, height: size.height)
        }
    }

    /// One axis' travel: half the free room left after the panel and its edge margin, signed by the band.
    private func offset(along extent: CGFloat, fraction: CGFloat, band: HudPosition.Band) -> CGFloat {
        let free = max(0, extent * ((1 - fraction) / 2 - edgeMargin))
        switch band {
        case .middle: return 0
        case .leading: return -free
        case .trailing: return free
        }
    }
}

extension CGRect {
    init(_ frame: HudPaneFrame) {
        self.init(x: CGFloat(frame.x), y: CGFloat(frame.y),
                  width: CGFloat(frame.width), height: CGFloat(frame.height))
    }
}

private extension HudPaneFrame {
    init(_ rect: CGRect) {
        self.init(x: Double(rect.minX), y: Double(rect.minY),
                  width: Double(rect.width), height: Double(rect.height))
    }
}

/// Hides ONE pane beneath its own full-pane overlay: that overlay is chromeless, so under window
/// translucency the pane below would show through it, and a hit-testable pane under it would steal the
/// overlay's first responder. Scoped to the covered pane alone — the sibling stays visible and interactive.
/// Applied INSIDE the arranged subview like `paneDim`, never on a wrapper.
private struct PaneOverlayCover: ViewModifier {
    let covered: Bool

    func body(content: Content) -> some View {
        content
            .opacity(covered ? 0 : 1)
            .allowsHitTesting(!covered)
    }
}
