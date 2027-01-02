import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStorePaneTests {
    // MARK: - split panes

    @Test func aNewSplitHasItsLaunchWhenAnnouncedAndSaved() throws {
        weak var row: Session?
        var events: [String?] = []
        let store = makeStore { event in
            guard event.kind == .paneSplit else { return }
            events.append(event.payload.status)
            #expect(row?.splitInitialCommand == "ssh split-host")
            #expect(row?.splitCommandWait == true)
            #expect(row?.splitFocused == false)
        }
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))
        row = session
        #expect(store.openSplit(session.id, command: "ssh split-host", wait: true, cwd: "/b", axis: .topBottom, focusesNewSplit: false))
        #expect(events == ["shown"])
        let saved = try #require(store.persistence.load().workspaces.flatMap(\.sessions).first { $0.id == session.id })
        #expect(saved.splitInitialCommand == "ssh split-host")
        #expect(saved.splitCommandWait == true)
        #expect(saved.splitCwd == "/b")
        #expect(saved.splitAxis == .topBottom)
    }

    @Test func openingASplitCannotReplaceAnOccupiedSlot() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))
        session.splitInitialCommand = "ssh original"
        let id = try #require(session.splitPaneIdentity)
        #expect(!store.openSplit(session.id, command: "other"))
        #expect(!session.hasSplit)
        store.setSplitVisibility(session.id, shown: true)
        #expect(!store.openSplit(session.id, command: "other"))
        store.setSplitVisibility(session.id, shown: false)
        #expect(!store.openSplit(session.id, command: "other", axis: .topBottom))
        #expect(!session.isSplit)
        #expect(session.splitAxis == .leftRight)
        #expect(session.splitPaneIdentity == id)
        #expect(session.splitInitialCommand == "ssh original")
    }

    /// `restore.capture` can fill the split capture slot mid-run, so closing the split has to drop it: left
    /// behind, a later re-split makes `isSplit` true again and the next launch arms the dead pane's command.
    @Test func closeSplitDropsTheCapturedSplitCommand() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.toggleSplit(session.id)
        session.splitForegroundCommand = ["htop"]
        session.pendingSplitForegroundCommand = ["htop"]

        store.closeSplit(session.id)

        #expect(session.splitForegroundCommand == nil)
        #expect(session.pendingSplitForegroundCommand == nil)
    }

    @Test func closeSplitHidesAndTearsDownSurface() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.isSplit = true
        session.hasSplit = true
        session.splitFocused = true
        let split = SpySurface()
        session.splitSurface = split
        session.splitCwd = "/var/log"
        session.splitRatio = 0.7
        session.splitAxis = .topBottom
        store.closeSplit(session.id)
        #expect(session.isSplit == false)
        #expect(session.hasSplit == false)
        #expect(session.splitFocused == false)
        #expect(session.splitSurface == nil)
        #expect(session.splitCwd == nil)
        #expect(session.initialSplitCwd == nil)
        #expect(session.splitRatio == nil) // teardown clears geometry too, so a fresh re-split opens even
        #expect(session.splitAxis == .leftRight)
        #expect(session.splitPaneIdentity == nil)
        #expect(split.teardownCount == 1)
    }

    @Test func closePaneEndsTheNamedPrimaryAndNeverTheLastPane() throws {
        var finalized: [UUID] = [], dropped: [UUID] = []
        let store = AppStore(persistence: makeStore().persistence, paneFinalizer: { finalized += $0 }, launchPaneDrop: { dropped += $0 })
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))
        store.toggleSplit(session.id)
        session.surface = SpySurface()
        let survivor = SpySurface()
        session.splitSurface = survivor
        let primary = session.paneIdentity
        let split = try #require(session.splitPaneIdentity)

        #expect(!store.closePane(session.id, identity: UUID()))
        #expect(store.closePane(session.id, identity: primary))
        #expect(!store.closePane(session.id, identity: split))

        #expect(finalized == [primary])
        #expect(dropped == [primary])
        #expect(store.session(withID: session.id) === session)
        #expect(session.paneIdentity == split)
        #expect(session.surface === survivor)
        #expect(survivor.teardownCount == 0)
    }

    @Test func closePrimaryPaneWithSplitKeepsSessionAndPromotesSurvivor() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        let primary = SpySurface(); session.surface = primary
        let splitIdentity = UUID()
        session.createSplitTerminal(id: splitIdentity)
        let split = SpySurface(); session.splitSurface = split
        session.isSplit = true
        session.hasSplit = true
        session.splitFocused = true
        session.splitCwd = "/var/log"
        session.splitTitle = "remote-host"
        _ = session.recordForegroundSample(["ssh", "host"], pane: .right)
        session.splitRatio = 0.3
        session.initialCommand = "ssh host" // a --command primary whose command has now exited
        let primaryIdentity = session.paneIdentity
        store.closePrimaryPane(session.id)
        #expect(store.session(withID: session.id) != nil)
        #expect(primary.teardownCount == 1)
        #expect(split.teardownCount == 0)
        #expect(split.promotedCount == 1)                 // the survivor is promoted to the primary role
        #expect(session.surface === split)
        #expect(session.splitSurface == nil)
        #expect(session.isSplit == false)
        #expect(session.hasSplit == false)
        #expect(session.splitFocused == false)            // no split anymore; the survivor is the main pane
        #expect(session.splitRatio == nil)                // promoted to single, so a later split opens even
        #expect(session.initialCommand == nil)            // the command pane is gone; a restart must NOT resurrect it
        #expect(session.currentCwd == "/var/log")
        #expect(session.oscTitle == "remote-host")
        #expect(session.savedForegroundCommand(of: .left) == ["ssh", "host"])
        session.currentCwd = "/moved"
        #expect(session.savedForegroundCommand(of: .left) == nil)
        #expect(session.splitCwd == nil)
        #expect(session.splitTitle == nil)
        #expect(session.splitForegroundCommand == nil)
        #expect(session.paneIdentity == splitIdentity)
        #expect(session.paneIdentity != primaryIdentity)
        #expect(session.splitPaneIdentity == nil)
        #expect(session.addressableSurface === split)
    }

    @Test func closePrimaryPanePromotesSplitCreationIdentity() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.surface = SpySurface()
        session.createSplitTerminal()
        session.splitSurface = SpySurface()
        session.isSplit = true
        session.hasSplit = true
        session.initialCommand = "ssh primary-host"
        session.splitInitialCommand = "ssh split-host"
        session.splitCommandWait = true

        store.closePrimaryPane(session.id)

        #expect(session.initialCommand == "ssh split-host")
        #expect(session.commandWait)
        #expect(session.splitInitialCommand == nil)
        #expect(!session.splitCommandWait)
    }

    // the survivor's role is primary now, so its exit runs `closePrimaryPane` and must collapse onto the
    // FRESH right pane rather than tearing it down.
    @Test func closePrimaryPaneAfterPromotionAndResplitCollapsesToNewSplit() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        let primary = SpySurface(); session.surface = primary
        session.createSplitTerminal()
        let firstSplit = SpySurface(); session.splitSurface = firstSplit
        session.isSplit = true
        session.hasSplit = true
        session.splitFocused = true
        store.closePrimaryPane(session.id)                 // primary exits → firstSplit promoted into main
        #expect(session.surface === firstSplit)
        #expect(session.splitSurface == nil)
        session.createSplitTerminal()
        let secondSplit = SpySurface(); session.splitSurface = secondSplit
        session.isSplit = true
        session.hasSplit = true
        session.splitFocused = true
        store.closePrimaryPane(session.id)                 // the promoted MAIN pane's own exit routes here
        #expect(store.session(withID: session.id) != nil)  // session survives — the split is promoted, not lost
        #expect(session.surface === secondSplit)           // the FRESH right pane took over the main slot
        #expect(session.splitSurface == nil)
        #expect(secondSplit.promotedCount == 1)
        #expect(secondSplit.teardownCount == 0)
        #expect(firstSplit.teardownCount == 1)             // the exited (promoted) main pane is torn down
    }

    @Test func closePrimaryPaneMigratesBothRestoreOverrideHalvesUp() {
        // both legs follow the survivor: the persisted pin AND any payload still armed for this launch.
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.surface = SpySurface()
        session.createSplitTerminal()
        session.splitSurface = SpySurface()
        session.isSplit = true
        session.hasSplit = true
        session.restoreCommand = "claude --resume primary"
        session.pendingRestoreCommand = "claude --resume primary"
        session.splitRestoreCommand = "tail -f /var/log/x"
        session.pendingSplitRestoreCommand = "tail -f /var/log/x"

        store.closePrimaryPane(session.id)

        #expect(session.restoreCommand == "tail -f /var/log/x")        // the survivor's pin replaces the dead primary's
        #expect(session.pendingRestoreCommand == "tail -f /var/log/x")
        #expect(session.splitRestoreCommand == nil)                    // nothing still describes the gone pane
        #expect(session.pendingSplitRestoreCommand == nil)
    }

    @Test(arguments: [true, false]) func closeSplitEndsFindOnlyOnTheClosedPane(findOnClosedPane: Bool) {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        let (left, right) = (SpySurface(), SpySurface())
        session.surface = left
        session.createSplitTerminal()
        session.splitSurface = right
        session.isSplit = true
        session.hasSplit = true
        session.searchActive = true
        session.searchSurface = findOnClosedPane ? right : left

        store.closeSplit(session.id)

        #expect(session.searchActive == !findOnClosedPane)
    }

    @Test func closeSplitClearsBothRestoreOverrideHalves() {
        // the right pane is gone, so its override describes nothing — and a payload left armed would fire
        // on the next manual ⌘D instead of the launch it was seeded for.
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.surface = SpySurface()
        session.createSplitTerminal()
        session.splitSurface = SpySurface()
        session.isSplit = true
        session.hasSplit = true
        session.restoreCommand = "claude --resume main"
        session.pendingRestoreCommand = "claude --resume main"
        session.splitRestoreCommand = "tail -f /var/log/x"
        session.pendingSplitRestoreCommand = "tail -f /var/log/x"

        store.closeSplit(session.id)

        #expect(session.splitRestoreCommand == nil)
        #expect(session.pendingSplitRestoreCommand == nil)
        // the surviving main pane keeps both of its halves
        #expect(session.restoreCommand == "claude --resume main")
        #expect(session.pendingRestoreCommand == "claude --resume main")
    }

    // MARK: - overlay

    @Test func overlayExitCodeRecordedAndSurvivesClose() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.openOverlay(session.id, command: "revdiff")
        #expect(session.overlayExitCode == nil)
        store.recordOverlayExit(session.id, code: 10)
        #expect(store.closeOverlay(session.id) == true)
        // the exit code survives close (read by session.overlay.result after the overlay vanishes)...
        #expect(session.overlayExitCode == 10)
        // ...and is reset when a new overlay opens.
        #expect(store.openOverlay(session.id, command: "revdiff") == true)
        #expect(session.overlayExitCode == nil)
    }

    // MARK: - hud

    @Test func closeHudRefusesAProgramOverlay() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.openOverlay(session.id, command: "htop", sizePercent: 60)
        #expect(store.closeHud(session.id) == false)
        #expect(session.overlayActive == true)
        #expect(session.overlayCommand == "htop")
    }

    @Test func openOverlayReplacesAHudButRefusesAProgram() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.openHud(session.id, spec: HudSpec(message: "one"), size: HudPanelSize(widthPercent: 20, heightPercent: 9))
        let generation = session.overlaySlotGeneration
        #expect(store.openOverlay(session.id, command: "htop") == true)
        #expect(session.hudSpec == nil)
        #expect(session.hudActive == false)
        #expect(session.overlayCommand == "htop")
        #expect(session.fullOverlayActive == true)
        // The generation changes so the new program gets its own host.
        #expect(session.overlaySurface == nil)
        #expect(session.overlaySlotGeneration > generation)
        // a RUNNING program still owns the slot against everything.
        #expect(store.openOverlay(session.id, command: "other") == false)
        #expect(store.openHud(session.id, spec: HudSpec(message: "x"),
                              size: HudPanelSize(widthPercent: 20, heightPercent: 9)) == false)
        #expect(session.overlayCommand == "htop")
        #expect(session.hudSpec == nil)
    }

    // MARK: - pane overlays

    // the open guard only proves the pane renders at REQUEST time; the deck realizes the surface later, so a
    // hide in between leaves the slot active with no surface and no program — `overlay result --pane right`
    // would answer "overlay still running" forever and `--block` would never return.
    @Test func hidingTheSplitRetiresAPaneOverlayThatNeverRealized() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.isSplit = true
        session.hasSplit = true
        session.splitSurface = SpySurface()
        #expect(store.openPaneOverlay(session.id, pane: .left, command: "revdiff") == nil)
        #expect(store.openPaneOverlay(session.id, pane: .right, command: "htop") == nil)
        store.toggleSplit(session.id) // hidden with the LEFT pane focused: the right pane stops rendering
        #expect(session.rightOverlay == nil)
        #expect(session.openPaneOverlays == [.left]) // the pane still laid out keeps its unrealized slot
        #expect(session.rightOverlayExitCode == nil)
    }

    @Test func hidingTheSplitKeepsARealizedPaneOverlayRunning() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.isSplit = true
        session.hasSplit = true
        session.splitSurface = SpySurface()
        store.openPaneOverlay(session.id, pane: .right, command: "htop")
        let right = SpySurface()
        session.rightOverlaySurface = right
        store.toggleSplit(session.id)
        #expect(session.rightOverlay?.command == "htop")
        #expect(session.rightOverlaySurface === right)
        #expect(right.teardownCount == 0)
        // and showing the split again leaves it exactly as it was.
        store.toggleSplit(session.id)
        #expect(session.openPaneOverlays == [.right])
    }

    @Test func aScratchOverlayOutlivesItsHiddenScratchAndEndsWithIt() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        let (left, _) = openBothPaneOverlays(store: store, session: session)
        #expect(store.openPaneOverlay(session.id, pane: .scratch, command: "lazygit") == .paneNotVisible)
        store.toggleScratch(session.id)
        let scratch = SpySurface(), overlay = SpySurface()
        session.scratchSurface = scratch
        #expect(store.openPaneOverlay(session.id, pane: .scratch, command: "lazygit") == nil)
        session.scratchOverlaySurface = overlay
        #expect(session.topmostSurface === overlay)

        store.toggleScratch(session.id)
        store.dropUnrealizedPaneOverlays(of: session)
        #expect(session.topmostSurface === left)
        store.closePrimaryPane(session.id)
        store.toggleScratch(session.id)
        #expect(session.topmostSurface === overlay)
        #expect(overlay.teardownCount == 0)

        store.closePaneOverlay(session.id, pane: .scratch)
        #expect(overlay.teardownCount == 1)
        #expect(session.topmostSurface === scratch)

        store.openPaneOverlay(session.id, pane: .scratch, command: "lazygit")
        let second = SpySurface()
        session.scratchOverlaySurface = second
        store.closeScratch(session.id)
        #expect(second.teardownCount == 1)
        #expect(scratch.teardownCount == 1)
        #expect(session.openPaneOverlays == [.left])

        store.toggleScratch(session.id)
        #expect(store.openPaneOverlay(session.id, pane: .scratch, command: "lazygit") == nil)
        store.toggleScratch(session.id)
        #expect(session.openPaneOverlays == [.left], "a program that never started must not block its caller")
    }

    @Test func closePrimaryPaneMigratesTheRightPaneOverlayWithItsExitCode() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.surface = SpySurface()
        session.isSplit = true
        session.hasSplit = true
        session.splitSurface = SpySurface()
        store.openPaneOverlay(session.id, pane: .left, command: "revdiff")
        store.openPaneOverlay(session.id, pane: .right, command: "htop", cwd: "/r", backgroundColor: "#222222")
        let left = SpySurface(), right = SpySurface()
        session.leftOverlaySurface = left
        session.rightOverlaySurface = right
        store.recordPaneOverlayExit(session.id, pane: .right, code: 9)
        store.closePrimaryPane(session.id)
        #expect(left.teardownCount == 1)
        #expect(right.teardownCount == 0)
        #expect(session.leftOverlay == PaneOverlay(command: "htop", cwd: "/r", backgroundColor: "#222222"))
        #expect(session.leftOverlaySurface === right)
        #expect(session.leftOverlayExitCode == 9)
        #expect(session.rightOverlay == nil)
        #expect(session.rightOverlaySurface == nil)
        #expect(session.rightOverlayExitCode == nil)
        #expect(session.openPaneOverlays == [.left])
    }

    @Test func pendingCloseFinalizationFreesBothPaneOverlays() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        let (left, right) = openBothPaneOverlays(store: store, session: session)
        #expect(store.softCloseSession(session.id, grace: 60) == true)
        #expect(left.teardownCount == 0) // the undo window keeps the surfaces alive
        store.finalizeAllPendingCloses()
        #expect(left.teardownCount == 1)
        #expect(right.teardownCount == 1)
        #expect(session.openPaneOverlays.isEmpty)
        #expect(session.leftOverlayExitCode == nil)
    }

    private func openBothPaneOverlays(store: AppStore, session: Session) -> (SpySurface, SpySurface) {
        session.isSplit = true
        session.hasSplit = true
        session.splitSurface = SpySurface()
        store.openPaneOverlay(session.id, pane: .left, command: "revdiff")
        store.openPaneOverlay(session.id, pane: .right, command: "htop")
        let left = SpySurface(), right = SpySurface()
        session.leftOverlaySurface = left
        session.rightOverlaySurface = right
        store.recordPaneOverlayExit(session.id, pane: .left, code: 1)
        return (left, right)
    }

    // MARK: - status-pane reconcile on pane teardown

    @Test func setAgentIndicatorCoercesRightToLeftWithoutLiveSplit() {
        // a promoted survivor's shell keeps its baked `AGTERM_PANE=right`, so the agent-status hook re-emits
        // `--pane right` on every status AFTER promotion — but there is no right pane. `setAgentIndicator`
        // coerces `.right` to `.left` when the session has no split (`hasSplit` false), so a post-promotion
        // status can't re-create the `split:false` + `statusPane:"right"` contradiction and the sole
        // `.left`-role-aware pane can still keystroke-clear it. (Drives what the agent-status wrapper does;
        // host-free, CI-covered.)
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        // an actual PROMOTED SURVIVOR: split, exit the primary (survivor promotes), then the still-.right-baked
        // hook fires the next status — the reviewer's exact scenario.
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.createSplitTerminal()
        session.surface = SpySurface(); session.splitSurface = SpySurface()
        session.isSplit = true; session.hasSplit = true
        store.closePrimaryPane(session.id) // primary exits → survivor promoted, hasSplit/splitSurface cleared
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .right), forSession: session.id)
        #expect(session.agentIndicator.statusPane == .left)                      // coerced — no live split
        #expect(session.agentIndicator.clearedBy(pane: .left, keystroke: .other, reset: .firstKey))  // the sole (left) pane clears it
        // and the tree agrees: split:false with statusPane "left", never the contradictory "right".
        let node = store.controlTree().workspaces[0].sessions.first
        #expect(node?.split == false)
        #expect(node?.statusPane == "left")
        // a session with a LIVE split keeps `.right` — the right pane really exists (incl. a hidden-but-live split).
        let split = store.addSession(toWorkspace: ws.id, cwd: "/b")!
        split.hasSplit = true; split.splitSurface = SpySurface()
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .right), forSession: split.id)
        #expect(split.agentIndicator.statusPane == .right)                    // kept — a live split owns it
    }

    @Test func aChosenPaneOutlastsARepeatedBlockButNotAnotherPaneOrANewCompletion() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        func write(_ status: AgentStatus, _ pane: StatusPane?) {
            store.applyControlStatus(AgentIndicator(status: status, statusPane: pane), forSession: session.id)
        }
        store.setSplitVisibility(session.id, shown: true)
        write(.blocked, .left)
        store.setSplitVisibility(session.id, shown: false)
        #expect(!session.keepsChosenPane)

        session.choosePane(split: true)
        write(.blocked, nil)
        #expect(session.keepsChosenPane)
        write(.blocked, .right)
        #expect(!session.keepsChosenPane)

        session.choosePane(split: false)
        write(.active, .right)
        #expect(session.keepsChosenPane)
        write(.blocked, .right)
        #expect(!session.keepsChosenPane)

        session.choosePane(split: false)
        write(.completed, .right)
        session.choosePane(split: false)
        write(.completed, .right)
        #expect(!session.keepsChosenPane)
    }

    // regression: the visit clears an auto-reset status, and its unknown pane was then revealed as the left one
    @Test func aVisitRevealsNoPaneForAStatusOfAPaneUnknownHere() throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id, split: true)
        store.selectSession(nil)
        store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: .identity(UUID()),
                                                   changedAt: 1, autoReset: true), forSession: row.id)

        #expect(store.selectSession(row.id) == nil)
        #expect(row.agentIndicator.status == .idle)
    }

    @Test func aRedeliveredOriginStatusKeepsTheChosenPaneAndANewOneDoesNot() throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)
        row.hasSplit = true
        func blocked(at stamp: Double) -> PresentationStatus {
            PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil, changedAt: stamp)
        }
        store.applyRemoteStatus(blocked(at: 1), forSession: row.id)
        row.choosePane(split: true)

        store.applyRemoteStatus(blocked(at: 1), forSession: row.id)
        #expect(row.keepsChosenPane)
        store.applyRemoteStatus(nil, forSession: row.id)
        store.applyRemoteStatus(blocked(at: 1), forSession: row.id)
        #expect(row.keepsChosenPane)

        store.applyRemoteStatus(nil, forSession: row.id)
        store.applyRemoteStatus(blocked(at: 2), forSession: row.id)
        #expect(!row.keepsChosenPane)

        let origin = store.addSession(toWorkspace: store.addWorkspace(name: "origin").id, cwd: "/a")!
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: origin.id)
        store.applyRemoteStatus(store.presentationStatus(of: origin), forSession: row.id)
        row.choosePane(split: true)
        // the origin repeats the block while the stream is down
        store.applyRemoteStatus(nil, forSession: row.id)
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: origin.id)
        store.applyRemoteStatus(store.presentationStatus(of: origin), forSession: row.id)
        #expect(row.keepsChosenPane)

        var unmatched = try #require(store.presentationStatus(of: origin))
        unmatched.pane = .identity(UUID())
        unmatched.attentionSince = 1
        store.applyRemoteStatus(unmatched, forSession: row.id)
        row.choosePane(split: true)
        var matched = unmatched
        matched.pane = .identity(try #require(row.remotePresentation?.binding.remotePane(forLocal: row.paneIdentity)))
        matched.attentionSince = 2
        store.applyRemoteStatus(matched, forSession: row.id)
        #expect(!row.keepsChosenPane)
    }
}
