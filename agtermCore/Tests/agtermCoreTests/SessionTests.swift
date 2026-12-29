import Foundation
import Testing
@testable import agtermCore

@MainActor
struct SessionTests {
    @Test(arguments: [ControlAskOutcome.answered, .escaped, .cancelled])
    func askResolutionRequiresCurrentIDAndClearsPlacement(outcome: ControlAskOutcome) {
        let session = Session(initialCwd: "/tmp")
        let ask = PendingAsk(id: "first", title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
        let result = outcome == .answered
            ? ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0)
            : ControlAskResult(result: outcome)
        #expect(session.openAsk(ask, paneIdentity: session.paneIdentity))
        #expect(!session.resolveAsk(id: "stale", result))
        #expect(!session.cancelAsk(id: "stale"))
        #expect(!session.resolveAsk(id: ask.id, ControlAskResult(result: .pending)))
        #expect(session.askPending == ask)
        #expect(session.askPaneIdentity == session.paneIdentity)

        if outcome == .cancelled {
            #expect(session.cancelAsk(id: ask.id))
        } else {
            #expect(session.resolveAsk(id: ask.id, result))
        }
        #expect(session.askPending == nil)
        #expect(session.askPaneIdentity == nil)
        #expect(session.askTargetPane == nil)

        let next = PendingAsk(id: "next", title: "Again?", buttons: ask.buttons)
        #expect(session.openAsk(next))
        #expect(!session.resolveAsk(id: ask.id, result))
        #expect(!session.cancelAsk(id: ask.id))
        #expect(session.askPending == next)
    }

    @Test func primarySurfaceHostRevisionChangesOnlyForLiveReplacement() {
        let session = Session(initialCwd: "/Users/user")
        let original = FakeSurface()
        let replacement = FakeSurface()

        #expect(session.primarySurfaceHostRevision == 0)
        session.surface = original
        #expect(session.primarySurfaceHostRevision == 0) // lazy creation must not force a second mount
        session.surface = original
        #expect(session.primarySurfaceHostRevision == 0) // assigning the same instance is still stable
        session.surface = replacement
        #expect(session.primarySurfaceHostRevision == 1) // promotion replaces the hosted AppKit view
    }

    @Test func cwdForPaneResolvesPaneSpecificDirectory() {
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        session.currentCwd = "/repo/primary"
        session.splitCwd = "/var/log"
        #expect(session.cwd(for: .left) == "/repo/primary")
        #expect(session.cwd(for: .scratch) == "/repo/primary")
        #expect(session.cwd(for: .right) == "/var/log")

        session.splitCwd = nil
        session.initialSplitCwd = "/var/restored"
        #expect(session.cwd(for: .right) == "/var/restored")

        session.initialSplitCwd = nil
        #expect(session.cwd(for: .right) == "/repo/primary")

        session.scratchCwd = "/repo/docs"
        #expect(session.cwd(for: .scratch) == "/repo/docs")
        #expect(session.cwd(for: .left) == "/repo/primary")
        #expect(session.focusedCwd == "/repo/primary")
    }

    @Test func localWorkingDirectoryOnARemoteSessionFallsBackToHomeUnlessThePathIsALocalDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-session-tests-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("twin", isDirectory: true)
        let file = root.appendingPathComponent("plain.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }

        let session = Session(initialCwd: "/home", remoteHost: "user@box")
        #expect(session.localWorkingDirectory(reported: directory.path, homeDirectory: "/home") == directory.path)
        let missing = root.appendingPathComponent("missing").path
        #expect(session.localWorkingDirectory(reported: missing, homeDirectory: "/home") == "/home")
        #expect(session.localWorkingDirectory(reported: file.path, homeDirectory: "/home") == "/home")
    }

    @Test func paneRoleResolvesTokenToItsCurrentSlot() {
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        session.surface = FakeSurface(paneToken: "main-tok")
        session.splitSurface = FakeSurface(paneToken: "split-tok")
        session.scratchSurface = FakeSurface(paneToken: "scratch-tok")

        #expect(session.paneRole(forToken: "main-tok") == .left)
        #expect(session.paneRole(forToken: "split-tok") == .right)
        #expect(session.paneRole(forToken: "scratch-tok") == .scratch)
        // no match — the caller then falls back to the baked --pane role.
        #expect(session.paneRole(forToken: "") == nil)
        #expect(session.paneRole(forToken: "no-such-tok") == nil)
    }

    @Test(arguments: [
        ("split-tok", StatusPane.left, Session.PaneAddress.pane(.right)),
        ("split-tok", nil, .pane(.right)),
        ("gone", .scratch, .pane(.scratch)),
        ("gone", nil, .unknownToken("gone")),
        ("", .right, .pane(.right)),
        ("", nil, .pane(nil)),
        (nil, .left, .pane(.left)),
        (nil, nil, .pane(nil)),
    ] as [(String?, StatusPane?, Session.PaneAddress)])
    func paneAddressPrefersALiveTokenAndRefusesAnUnknownOneGivenAlone(token: String?, pane: StatusPane?,
                                                                      expected: Session.PaneAddress) {
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        session.surface = FakeSurface(paneToken: "main-tok")
        session.splitSurface = FakeSurface(paneToken: "split-tok")

        #expect(session.paneAddress(token: token, pane: pane) == expected)
    }

    @Test func takePendingRestoreOverrideReturnsEachPaneValueOnce() {
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        session.pendingRestoreCommand = "claude --resume main"
        session.pendingSplitRestoreCommand = "tail -f /var/log/x"

        #expect(session.takePendingRestoreOverride(pane: .left) == "claude --resume main")
        #expect(session.pendingSplitRestoreCommand == "tail -f /var/log/x")
        #expect(session.takePendingRestoreOverride(pane: .right) == "tail -f /var/log/x")
        #expect(session.takePendingRestoreOverride(pane: .left) == nil)
        #expect(session.takePendingRestoreOverride(pane: .right) == nil)
    }

    @Test func clearPendingForegroundCommandsDropsBothCapturesAndKeepsTheRestorePins() {
        // the launch parks captures in the pending slots until each surface mounts, so clearing the persisted fields alone leaves them armed.
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        session.pendingForegroundCommand = ["tee", "/tmp/m"]
        session.pendingSplitForegroundCommand = ["tail", "-f", "/var/log/x"]
        session.restoreCommand = "claude --resume main"
        session.pendingRestoreCommand = session.restoreCommand

        session.clearPendingForegroundCommands()
        #expect(session.takePendingForegroundCommand(pane: .left) == nil)
        #expect(session.takePendingForegroundCommand(pane: .right) == nil)
        #expect(session.takePendingRestoreOverride(pane: .left) == "claude --resume main")
        #expect(session.restoreCommand == "claude --resume main")
    }

    @Test func clearPendingRestoreOverridesDropsBothPayloadsAndKeepsThePins() {
        // the same object comes back on undo, so an unconsumed payload must not survive the round trip.
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        session.restoreCommand = "claude --resume main"
        session.splitRestoreCommand = "tail -f /var/log/x"
        session.pendingRestoreCommand = session.restoreCommand
        session.pendingSplitRestoreCommand = session.splitRestoreCommand
        session.foregroundCommand = ["tee", "/tmp/m"]
        session.splitForegroundCommand = ["tail", "-f", "/var/log/x"]
        session.pendingForegroundCommand = session.foregroundCommand
        session.pendingSplitForegroundCommand = session.splitForegroundCommand

        session.clearPendingRestoreOverrides()
        #expect(session.takePendingRestoreOverride(pane: .left) == nil)
        #expect(session.takePendingRestoreOverride(pane: .right) == nil)
        #expect(session.takePendingForegroundCommand(pane: .left) == nil)
        #expect(session.takePendingForegroundCommand(pane: .right) == nil)
        #expect(session.restoreCommand == "claude --resume main")
        #expect(session.splitRestoreCommand == "tail -f /var/log/x")
        #expect(session.foregroundCommand == ["tee", "/tmp/m"])
        #expect(session.splitForegroundCommand == ["tail", "-f", "/var/log/x"])
    }

    @Test func focusedPaneAndRendersPaneNeverDisagreeAboutTheFocusedSide() {
        let session = Session(initialCwd: "/repo")
        session.createSplitTerminal()
        for combination in 0..<8 {
            session.isSplit = combination & 1 != 0
            session.splitFocused = combination & 2 != 0
            session.splitSurface = combination & 4 != 0 ? FakeSurface() : nil
            #expect(session.rendersPane(session.focusedPane),
                    "the focused pane must always be one the deck lays out [\(combination)]")
        }
    }

    @Test func topmostSurfaceRanksTheFocusedPaneOverlayBelowScratchAndTheSessionOverlay() {
        let session = Session(initialCwd: "/repo")
        let primary = FakeSurface(), scratch = FakeSurface(), overlay = FakeSurface(), leftOverlay = FakeSurface()
        session.surface = primary
        session.scratchSurface = scratch
        session.overlaySurface = overlay
        session.leftOverlay = PaneOverlay(command: "revdiff")
        session.leftOverlaySurface = leftOverlay
        #expect(session.topmostSurface === leftOverlay)
        session.scratchActive = true
        #expect(session.topmostSurface === scratch)
        session.overlayActive = true
        #expect(session.topmostSurface === overlay)
        session.overlayActive = false
        session.scratchActive = false
        session.leftOverlay = nil
        #expect(session.topmostSurface === primary)
    }

    @Test func topmostSurfaceIsNilWhileACoveringPaneOverlayHasNotRealized() {
        let session = Session(initialCwd: "/repo")
        session.surface = FakeSurface()
        session.leftOverlay = PaneOverlay(command: "revdiff")
        #expect(session.topmostSurface == nil)
    }

    @Test func focusTargetReachesTheRequestedPaneUnderAHud() {
        let session = Session(initialCwd: "/repo")
        let primary = FakeSurface(), split = FakeSurface(), overlay = FakeSurface()
        session.createSplitTerminal()
        session.surface = primary
        session.splitSurface = split
        session.isSplit = true
        session.overlaySurface = overlay
        session.overlayActive = true
        session.hudSpec = HudSpec(message: "gathering options")

        #expect(session.focusTarget(wantSplit: true) === split)
        #expect(session.focusTarget(wantSplit: false) === primary)
        session.hudSpec = nil
        #expect(session.focusTarget(wantSplit: true) === overlay, "a program overlay hides the requested pane")
    }
}

private final class FakeSurface: TerminalSurface {
    var paneToken: String
    var teardownCount = 0
    /// Defaults to a live terminal, the state a surface parked in a session slot reaches a beat later; the
    /// stranded-slot cases set it false.
    var isRealized = true
    init(paneToken: String = "") { self.paneToken = paneToken }
    func teardown() { teardownCount += 1 }
    func promoteToPrimaryPane() {}
}
