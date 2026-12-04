import Foundation
import Observation
import Testing
@testable import agtermCore

private final class Flag: @unchecked Sendable {
    private(set) var isSet = false
    func set() { isSet = true }
}

private final class RunningDaemons: @unchecked Sendable {
    var ids: Set<UUID> = []
    func probe(_ id: UUID) -> DaemonProbe { ids.contains(id) ? .running(leader: 7) : .absent }
}

private final class DraftCollector {
    var items: [ControlEventDraft] = []
    var progress: [ControlEventPayload] { items.filter { $0.kind == .progress }.map(\.payload) }
}

@MainActor
struct AppStoreProgressTests {
    @MainActor private struct Fixture {
        let store: AppStore
        let session: Session
        let events: DraftCollector
        var left: String { session.surface?.paneToken ?? "" }
        var right: String { session.splitSurface?.paneToken ?? "" }
        var scratch: String { session.scratchSurface?.paneToken ?? "" }
    }

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1000 + seconds) }
    private let running = ProgressReport.update(PaneProgress(state: .set, percent: 42))

    private func fixture(split: Bool = false, scratch: Bool = false, daemons: RunningDaemons? = nil,
                         headless: Bool = false) throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let events = DraftCollector()
        let store = AppStore(persistence: PersistenceStore(directory: dir), controlEventSink: { events.items.append($0) },
                             paneFinalizer: nil, daemonProbe: daemons.map { daemons in { daemons.probe($0) } }, headless: headless)
        let work = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: work.id, cwd: "/w"))
        session.surface = SpySurface(paneToken: session.paneIdentity.uuidString)
        if split {
            store.setSplitVisibility(session.id, shown: true)
            session.splitSurface = SpySurface(paneToken: try #require(session.splitPaneIdentity).uuidString)
        }
        if scratch { session.scratchSurface = SpySurface(paneToken: UUID().uuidString) }
        events.items.removeAll()
        return Fixture(store: store, session: session, events: events)
    }

    private func node(_ f: Fixture) -> ControlSessionNode? {
        f.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == f.session.id.uuidString }
    }

    @discardableResult private func overlay(_ f: Fixture, pane: OverlayPane? = nil, sizePercent: Int? = nil) -> SpySurface {
        let surface = SpySurface()
        if let pane {
            #expect(f.store.openPaneOverlay(f.session.id, pane: pane, command: "build") == nil)
            f.session.setPaneOverlaySurface(surface, pane: pane)
        } else {
            #expect(f.store.openOverlay(f.session.id, command: "build", sizePercent: sizePercent))
            f.session.overlaySurface = surface
        }
        return surface
    }

    @Test func reportEmitsStartedWithPaneAndState() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))

        let payload = try #require(f.events.progress.first)
        #expect(f.events.progress.count == 1)
        #expect(payload.transition == "started")
        #expect(payload.state == "set")
        #expect(payload.percent == 42)
        #expect(payload.pane == "left")
        #expect(payload.reason == nil)
    }

    @Test func percentOnlyReportEmitsNothing() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .set, percent: 60)), token: f.left, session: f.session, now: at(1))
        #expect(f.events.progress.count == 1)
        #expect(f.store.shownProgress(of: f.session)?.progress.percent == 60)
    }

    @Test func aQueuedPercentPublishesWithoutAnotherReport() async throws {
        let f = try fixture()
        var now = at(0)
        f.store.progressNow = { now }
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .set, percent: 60)), token: f.left, session: f.session, now: at(0.05))
        #expect(f.store.shownProgress(of: f.session)?.progress.percent == 42)

        now = at(0.2)

        for _ in 0..<250 where f.store.shownProgress(of: f.session)?.progress.percent != 60 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(f.store.shownProgress(of: f.session)?.progress.percent == 60)
    }

    @Test func removeClearsWithReason() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(.remove, token: f.left, session: f.session, now: at(1))

        let cleared = try #require(f.events.progress.last)
        #expect(cleared.transition == "cleared")
        #expect(cleared.reason == "remove")
        #expect(cleared.state == nil)
        #expect(f.store.shownProgress(of: f.session) == nil)
    }

    @Test func removeWithoutAReportEmitsNothing() throws {
        let f = try fixture()
        f.store.reportProgress(.remove, token: f.left, session: f.session, now: at(0))
        #expect(f.events.progress.isEmpty)
    }

    @Test func tickExpiresAfterTheLifetime() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        #expect(f.store.nextProgressWake == at(15))

        f.store.tickProgress(now: at(15))
        #expect(f.events.progress.last?.reason == "expired")
        #expect(f.store.shownProgress(of: f.session) == nil)
        #expect(f.store.nextProgressWake == nil)
    }

    @Test func rowFollowsTheFocusedPaneOnly() throws {
        let f = try fixture(split: true)
        f.store.reportProgress(running, token: f.right, session: f.session, now: at(0))
        f.session.splitFocused = false
        #expect(f.store.shownProgress(of: f.session) == nil)

        f.session.splitFocused = true
        #expect(f.store.shownProgress(of: f.session)?.progress.percent == 42)
        #expect(f.store.shownProgress(of: f.session)?.pane == .split)
    }

    @Test(arguments: [
        (TerminalZoomSurface.primary, PaneProgress(state: .set, percent: 42), "left: 42%"),
        (.split, PaneProgress(state: .error, percent: nil), "right: error"),
        (.split, PaneProgress(state: .error, percent: 30), "right: error 30%"),
        (.primary, PaneProgress(state: .pause, percent: nil), "left: paused"),
        (.primary, PaneProgress(state: .pause, percent: 70), "left: paused 70%"),
        (.scratch, PaneProgress(state: .indeterminate, percent: nil), "scratch: in progress"),
        (.overlayLeft, PaneProgress(state: .set, percent: 5), "overlay-left: 5%"),
    ] as [(TerminalZoomSurface, PaneProgress, String)])
    func shownProgressLabelNamesPaneAndState(pane: TerminalZoomSurface, progress: PaneProgress, label: String) {
        #expect(ShownProgress(pane: pane, progress: progress).label == label)
    }

    @Test func rowShowsTheScratchWhileItIsShown() throws {
        let f = try fixture(scratch: true)
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .error, percent: nil)), token: f.scratch, session: f.session, now: at(0))

        f.session.scratchActive = true
        #expect(f.store.shownProgress(of: f.session)?.progress.state == .error)
        #expect(f.store.shownProgress(of: f.session)?.pane == .scratch)
        f.session.scratchActive = false
        #expect(f.store.shownProgress(of: f.session)?.progress.state == .set)
    }

    // a row read before the shown scratch's surface existed stopped observing progress, so its first bar never drew
    @Test func aRowReadWithNoSurfaceOnScreenStillObservesProgress() throws {
        let f = try fixture()
        f.session.scratchActive = true
        let fired = Flag()
        withObservationTracking { _ = f.store.shownProgress(of: f.session) } onChange: { fired.set() }
        let scratch = SpySurface(paneToken: UUID().uuidString)
        f.session.scratchSurface = scratch

        f.store.reportProgress(running, token: scratch.paneToken, session: f.session, now: at(0))

        #expect(fired.isSet)
        #expect(f.store.shownProgress(of: f.session)?.pane == .scratch)
    }

    // a focused split whose surface was not realized yet fell back to the left surface and showed its bar
    @Test func aFocusedSplitShowsItsOwnBarBeforeAndAfterMount() throws {
        let f = try fixture(split: true)
        let identity = try #require(f.session.splitPaneIdentity).uuidString
        f.session.splitSurface = nil
        f.session.splitFocused = true
        f.store.reportProgress(running, token: identity, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: 5)), token: f.left, session: f.session, now: at(5))
        let shown = ShownProgress(pane: .split, progress: PaneProgress(state: .set, percent: 42))
        #expect(f.store.shownProgress(of: f.session) == shown)

        f.session.splitSurface = SpySurface(paneToken: identity)

        #expect(f.store.shownProgress(of: f.session) == shown)
        #expect(f.store.nextProgressWake == at(15))
    }

    @Test func treeListsAPaneWithoutASurface() throws {
        let f = try fixture(split: true)
        let identity = try #require(f.session.splitPaneIdentity).uuidString
        f.session.splitSurface = nil

        f.store.reportProgress(running, token: identity, session: f.session, now: at(0))

        #expect(node(f)?.progress == [ControlPaneProgress(pane: "right", state: "set", percent: 42)])
    }

    @Test func treeListsEachReportingPane() throws {
        let f = try fixture(split: true, scratch: true)
        #expect(node(f)?.progress == nil)

        f.store.reportProgress(.update(PaneProgress(state: .indeterminate, percent: nil)), token: f.scratch, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.right, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: f.left, session: f.session, now: at(0))

        #expect(node(f)?.progress == [
            ControlPaneProgress(pane: "left", state: "pause", percent: nil),
            ControlPaneProgress(pane: "right", state: "set", percent: 42),
            ControlPaneProgress(pane: "scratch", state: "indeterminate", percent: nil),
        ])
    }

    @Test func swapKeepsProgressWithItsPane() throws {
        let f = try fixture(split: true)
        let token = f.right
        f.store.reportProgress(running, token: token, session: f.session, now: at(0))

        _ = f.store.swapPanes(f.session.id)

        #expect(f.left == token)
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    @Test func closingTheSplitClearsItsProgress() throws {
        let f = try fixture(split: true)
        f.store.reportProgress(running, token: f.right, session: f.session, now: at(0))

        f.store.closeSplit(f.session.id)

        #expect(f.events.progress.last?.reason == "closed")
        #expect(f.events.progress.last?.pane == "right")
        #expect(node(f)?.progress == nil)
    }

    @Test func closingTheScratchClearsItsProgress() throws {
        let f = try fixture(scratch: true)
        f.store.reportProgress(running, token: f.scratch, session: f.session, now: at(0))

        f.store.closeScratch(f.session.id)

        #expect(f.events.progress.last?.reason == "closed")
        #expect(f.events.progress.last?.pane == "scratch")
    }

    @Test func closingTheSessionClearsEveryPane() throws {
        let f = try fixture(split: true)
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.right, session: f.session, now: at(0))

        f.store.closeSession(f.session.id)

        #expect(f.events.progress.filter { $0.reason == "closed" }.count == 2)
        #expect(f.store.nextProgressWake == nil)
    }

    @Test func restartingAPaneClearsItAsReplaced() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))

        f.store.clearPaneOwnedState(f.session.id, pane: .left)

        #expect(f.events.progress.last?.reason == "replaced")
        #expect(f.store.shownProgress(of: f.session) == nil)
    }

    @Test func closingASplitWithoutASurfaceClearsItsProgress() throws {
        let f = try fixture(split: true)
        let identity = try #require(f.session.splitPaneIdentity).uuidString
        f.session.splitSurface = nil
        f.store.reportProgress(running, token: identity, session: f.session, now: at(0))

        f.store.closeSplit(f.session.id)

        #expect(f.events.progress.last?.reason == "closed")
        #expect(f.events.progress.last?.pane == "right")
        #expect(f.store.nextProgressWake == nil)
    }

    // agterm-server restarts a surfaceless pane under the same identity, so a kept entry reached the new shell
    @Test func restartingAPaneWithoutASurfaceClearsItAsReplaced() throws {
        let f = try fixture(split: true)
        let identity = try #require(f.session.splitPaneIdentity).uuidString
        f.session.splitSurface = nil
        f.store.reportProgress(running, token: identity, session: f.session, now: at(0))

        f.store.clearPaneOwnedState(f.session.id, pane: .right)

        #expect(f.events.progress.last?.reason == "replaced")
        #expect(f.store.nextProgressWake == nil)
    }

    // agterm-server respawns a surfaceless parent under the same identity, so a kept entry reached the new shell
    @Test func aRespawnedParentWithoutASurfaceDropsItsReportAndKeepsTheScratch() throws {
        let f = try fixture(scratch: true)
        _ = try f.store.addCompanion(to: f.session.id).get()
        f.session.surface = nil
        f.store.reportProgress(running, token: f.session.paneIdentity.uuidString, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.scratch, session: f.session, now: at(0))

        #expect(f.store.closePrimaryPane(f.session.id) == .respawned)

        #expect(f.events.progress.last?.reason == "exited")
        #expect(f.events.progress.last?.pane == "left")
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "scratch", state: "set", percent: 42)])
    }

    @Test func anEndedSessionDropsItsPanesReportsAndKeepsTheScratch() throws {
        let f = try fixture(split: true, scratch: true)
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.right, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.scratch, session: f.session, now: at(0))

        f.store.markSessionEnded(f.session.id)

        #expect(f.events.progress.filter { $0.reason == "exited" }.compactMap(\.pane).sorted() == ["left", "right"])
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "scratch", state: "set", percent: 42)])
    }

    @Test func aCommandWritesARealizedPaneAndAnswersItsSlot() throws {
        let f = try fixture(split: true)

        #expect(f.store.writeProgress(ControlProgressWrite(report: running, pane: .split), session: f.session, now: at(0)) == .success(.split))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "right", state: "set", percent: 42)])
        #expect(f.events.progress.last?.transition == "started")
        #expect(f.events.progress.last?.pane == "right")
        #expect(f.store.nextProgressWake == at(15))
    }

    @Test func aCommandAndTheProgramShareOneEntry() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        let paused = ProgressReport.update(PaneProgress(state: .pause, percent: 42))

        #expect(f.store.writeProgress(ControlProgressWrite(report: paused), session: f.session, now: at(5)) == .success(.primary))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "left", state: "pause", percent: 42)])
        #expect(f.store.nextProgressWake == at(20))

        #expect(f.store.writeProgress(ControlProgressWrite(report: .remove), session: f.session, now: at(6)) == .success(.primary))
        #expect(node(f)?.progress == nil)
        #expect(f.events.progress.last?.reason == "remove")
    }

    @Test func aHiddenLiveSplitWithARunningDaemonTakesTheWrite() throws {
        let daemons = RunningDaemons()
        let f = try fixture(split: true, daemons: daemons)
        let split = try #require(f.session.splitPaneIdentity)
        f.session.splitSurface = nil
        daemons.ids = [split]

        #expect(f.store.writeProgress(ControlProgressWrite(report: running, pane: .split), session: f.session, now: at(0)) == .success(.split))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "right", state: "set", percent: 42)])
    }

    @Test func aPaneWhoseShellIsGoneIsRefused() throws {
        let f = try fixture(split: true, daemons: RunningDaemons())
        f.session.splitSurface = nil

        let refused = f.store.writeProgress(ControlProgressWrite(report: running, pane: .split), session: f.session, now: at(0))

        #expect(refused == .failure(ProgressWriteRefusal(message: "no running terminal in right")))
        #expect(node(f)?.progress == nil)
    }

    @Test func anUnrealizedSurfaceNeedsARunningDaemon() throws {
        let daemons = RunningDaemons()
        let f = try fixture(daemons: daemons)
        let surface = try #require(f.session.surface as? SpySurface)
        surface.isRealized = false
        let write = ControlProgressWrite(report: running)

        #expect(f.store.writeProgress(write, session: f.session, now: at(0)) == .failure(ProgressWriteRefusal(message: "no running terminal in left")))
        daemons.ids = [f.session.paneIdentity]
        #expect(f.store.writeProgress(write, session: f.session, now: at(0)) == .success(.primary))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    @Test(arguments: [TerminalZoomSurface.primary, .scratch])
    func anUnknownPaneIDIsRefusedWhateverThePane(pane: TerminalZoomSurface) throws {
        let f = try fixture(scratch: true)

        let refused = f.store.writeProgress(ControlProgressWrite(report: running, pane: pane, paneID: "stale"), session: f.session, now: at(0))

        #expect(refused == .failure(ProgressWriteRefusal(message: "unknown pane id: stale")))
        #expect(node(f)?.progress == nil)
    }

    @Test func aPaneIDWritesTheSlotItHoldsNow() throws {
        let f = try fixture(split: true)

        let written = f.store.writeProgress(ControlProgressWrite(report: running, paneID: f.right), session: f.session, now: at(0))

        #expect(written == .success(.split))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "right", state: "set", percent: 42)])
    }

    @Test func anOverlaySlotNeedsARealizedProgram() throws {
        let f = try fixture()
        let write = ControlProgressWrite(report: running, pane: .overlay)

        #expect(f.store.writeProgress(write, session: f.session, now: at(0)) == .failure(ProgressWriteRefusal(message: "no running terminal in overlay")))
        let surface = overlay(f)
        surface.isRealized = false
        #expect(f.store.writeProgress(write, session: f.session, now: at(0)) == .failure(ProgressWriteRefusal(message: "no running terminal in overlay")))
        surface.isRealized = true
        #expect(f.store.writeProgress(write, session: f.session, now: at(0)) == .success(.overlay))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "overlay", state: "set", percent: 42)])
        #expect(f.store.shownProgress(of: f.session)?.pane == .overlay)
    }

    @Test func aHudInTheOverlaySlotIsRefused() throws {
        let f = try fixture()
        f.store.openHud(f.session.id, command: "hud.sh", spec: HudSpec(message: "building"), file: "/tmp/agterm-x",
                        size: HudPanelSize(widthPercent: 30, heightPercent: 8))
        f.session.overlaySurface = SpySurface()

        let written = f.store.writeProgress(ControlProgressWrite(report: running, pane: .overlay), session: f.session, now: at(0))

        #expect(written == .failure(ProgressWriteRefusal(message: "no running terminal in overlay")))
        #expect(node(f)?.progress == nil)
        #expect(f.events.progress.isEmpty)
    }

    @Test(arguments: [nil, OverlayPane.left] as [OverlayPane?])
    func aProgramHeldAtItsExitPromptIsRefused(pane: OverlayPane?) throws {
        let f = try fixture()
        overlay(f, pane: pane).childExitHeld = true
        let slot: TerminalZoomSurface = pane == nil ? .overlay : .overlayLeft

        let written = f.store.writeProgress(ControlProgressWrite(report: running, pane: slot), session: f.session, now: at(0))

        #expect(written == .failure(ProgressWriteRefusal(message: "no running terminal in \(slot.rawValue)")))
        #expect(node(f)?.progress == nil)
    }

    @Test func anOverlaysOwnTokenIsNoPaneID() throws {
        let f = try fixture()
        let surface = overlay(f)

        let written = f.store.writeProgress(ControlProgressWrite(report: running, paneID: surface.progressToken), session: f.session,
                                            now: at(0))

        #expect(written == .failure(ProgressWriteRefusal(message: "unknown pane id: \(surface.progressToken)")))
        #expect(node(f)?.progress == nil)
    }

    @Test func aScratchWritesUnderItsRealizedSurface() throws {
        let f = try fixture(scratch: true)

        #expect(f.store.writeProgress(ControlProgressWrite(report: running, pane: .scratch), session: f.session, now: at(0)) == .success(.scratch))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "scratch", state: "set", percent: 42)])
    }

    @Test func anAttachedRowsPaneNeedsItsRealizedSurface() throws {
        let daemons = RunningDaemons()
        let f = try fixture(daemons: daemons)
        let work = try #require(f.store.workspaces.first)
        let row = try #require(f.store.addSession(toWorkspace: work.id, cwd: "/r", remoteHost: "mac2"))
        let surface = SpySurface(paneToken: row.paneIdentity.uuidString)
        surface.isRealized = false
        row.surface = surface
        daemons.ids = [row.paneIdentity]

        #expect(f.store.writeProgress(ControlProgressWrite(report: running), session: row, now: at(0))
            == .failure(ProgressWriteRefusal(message: "no running terminal in left")))
        surface.isRealized = true
        #expect(f.store.writeProgress(ControlProgressWrite(report: running), session: row, now: at(0)) == .success(.primary))
    }

    @Test func aHeadlessStoreWritesOnlyADaemonBackedPane() throws {
        let f = try fixture(split: true, headless: true)
        f.session.surface = nil
        f.session.splitSurface = nil
        f.session.daemonBackedPanes = [f.session.paneIdentity]

        #expect(f.store.writeProgress(ControlProgressWrite(report: running), session: f.session, now: at(0)) == .success(.primary))
        #expect(f.store.writeProgress(ControlProgressWrite(report: running, pane: .split), session: f.session, now: at(0))
            == .failure(ProgressWriteRefusal(message: "no running terminal in right")))
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    @Test func promotionClearsAnExitedPrimaryWithoutASurface() throws {
        let f = try fixture(split: true)
        let identity = f.session.paneIdentity.uuidString
        f.session.surface = nil
        f.store.reportProgress(running, token: identity, session: f.session, now: at(0))

        #expect(f.store.closePrimaryPane(f.session.id) == .promoted)

        #expect(f.events.progress.last?.reason == "closed")
        #expect(f.events.progress.last?.pane == "left")
        #expect(f.store.nextProgressWake == nil)
    }

    // the respawned shell reuses the pane identity as its token, so a kept entry reappeared on it
    @Test func aRespawnedParentDropsTheExitedShellsReportAndKeepsTheScratch() throws {
        let f = try fixture(scratch: true)
        _ = try f.store.addCompanion(to: f.session.id).get()
        let token = f.left
        f.store.reportProgress(running, token: token, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.scratch, session: f.session, now: at(0))

        #expect(f.store.closePrimaryPane(f.session.id) == .respawned)
        f.session.surface = SpySurface(paneToken: token)

        #expect(f.events.progress.last?.reason == "exited")
        #expect(f.events.progress.last?.pane == "left")
        #expect(f.store.shownProgress(of: f.session) == nil)
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "scratch", state: "set", percent: 42)])
    }

    @Test func clearAllUsesTheGivenReason() throws {
        let f = try fixture(split: true)
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(running, token: f.right, session: f.session, now: at(0))

        f.store.clearAllProgress(reason: .disabled)

        #expect(f.events.progress.filter { $0.reason == "disabled" }.count == 2)
        #expect(node(f)?.progress == nil)
    }

    @Test func overlaysReportApartFromTheirPanesAndEachOther() throws {
        let f = try fixture(split: true)
        let session = overlay(f), left = overlay(f, pane: .left), right = overlay(f, pane: .right)
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: session.progressToken, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .error, percent: nil)), token: left.progressToken, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .set, percent: 7)), token: right.progressToken, session: f.session, now: at(0))

        #expect(node(f)?.progress == [
            ControlPaneProgress(pane: "left", state: "set", percent: 42),
            ControlPaneProgress(pane: "overlay", state: "pause", percent: nil),
            ControlPaneProgress(pane: "overlay-left", state: "error", percent: nil),
            ControlPaneProgress(pane: "overlay-right", state: "set", percent: 7),
        ])
        #expect(f.events.progress.map(\.pane) == ["left", "overlay", "overlay-left", "overlay-right"])
    }

    @Test func aShownOverlayOwnsTheRowEvenWithoutAReport() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        let surface = overlay(f, sizePercent: 50)
        #expect(f.store.shownProgress(of: f.session) == nil)

        f.store.reportProgress(.update(PaneProgress(state: .indeterminate, percent: nil)), token: surface.progressToken,
                               session: f.session, now: at(0))
        #expect(f.store.shownProgress(of: f.session)?.pane == .overlay)

        f.store.toggleOverlaysHidden(f.session.id, pane: nil)
        #expect(f.store.shownProgress(of: f.session)?.pane == .primary)
        f.store.toggleOverlaysHidden(f.session.id, pane: nil)
        #expect(f.store.shownProgress(of: f.session)?.progress.state == .indeterminate)
    }

    @Test func aFocusedPaneOverlayOwnsTheRowAndTheOtherPaneOverlayDoesNot() throws {
        let f = try fixture(split: true)
        let right = overlay(f, pane: .right)
        f.store.reportProgress(running, token: right.progressToken, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: f.left, session: f.session, now: at(0))

        f.session.splitFocused = true
        #expect(f.store.shownProgress(of: f.session)?.pane == .overlayRight)
        f.session.splitFocused = false
        #expect(f.store.shownProgress(of: f.session)?.pane == .primary)
    }

    @Test func theScratchCoversAPaneOverlayButNotASessionOverlay() throws {
        let f = try fixture(scratch: true)
        let pane = overlay(f, pane: .left)
        f.store.reportProgress(running, token: pane.progressToken, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: f.scratch, session: f.session, now: at(0))
        f.session.scratchActive = true
        #expect(f.store.shownProgress(of: f.session)?.pane == .scratch)

        let session = overlay(f)
        f.store.reportProgress(.update(PaneProgress(state: .error, percent: nil)), token: session.progressToken, session: f.session, now: at(0))
        #expect(f.store.shownProgress(of: f.session)?.pane == .overlay)
    }

    @Test func aShownPageOrHudLeavesThePaneOnTheRow() throws {
        let f = try fixture()
        let pane = overlay(f, pane: .left)
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(running, token: pane.progressToken, session: f.session, now: at(0))
        #expect(f.store.shownProgress(of: f.session)?.pane == .overlayLeft)

        let page = HtmlOverlay(source: .file(path: "/tmp/a/page.html", grantRoot: nil))
        #expect(f.store.openHtmlOverlay(f.session.id, pane: nil, overlay: page, sizePercent: nil) == nil)
        #expect(f.store.shownProgress(of: f.session)?.pane == .primary)

        f.store.closeOverlay(f.session.id)
        f.store.closePaneOverlay(f.session.id, pane: .left)
        f.store.openHud(f.session.id, command: "hud.sh", spec: HudSpec(message: "building"), file: "/tmp/agterm-x",
                        size: HudPanelSize(widthPercent: 30, heightPercent: 8))
        #expect(f.store.shownProgress(of: f.session)?.pane == .primary)
    }

    @Test func aFloatingPageKeepsAShownScratchOnTheRowAndAFullOneDoesNot() throws {
        let f = try fixture(scratch: true)
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .error, percent: nil)), token: f.scratch, session: f.session, now: at(0))
        f.session.scratchActive = true

        let page = HtmlOverlay(source: .file(path: "/tmp/a/page.html", grantRoot: nil))
        #expect(f.store.openHtmlOverlay(f.session.id, pane: nil, overlay: page, sizePercent: 60) == nil)
        #expect(f.store.shownProgress(of: f.session)?.pane == .scratch)

        #expect(f.store.resizeOverlay(f.session.id, sizePercent: nil))
        #expect(f.store.shownProgress(of: f.session)?.pane == .primary)
    }

    @Test func closingOverlaysClearsTheirProgress() throws {
        let f = try fixture()
        let session = overlay(f), pane = overlay(f, pane: .left)
        f.store.reportProgress(running, token: session.progressToken, session: f.session, now: at(0))
        f.store.reportProgress(running, token: pane.progressToken, session: f.session, now: at(0))

        f.store.closeOverlay(f.session.id)
        f.store.closePaneOverlay(f.session.id, pane: .left)

        #expect(f.events.progress.suffix(2).map(\.pane) == ["overlay", "overlay-left"])
        #expect(f.events.progress.suffix(2).allSatisfy { $0.reason == "closed" })
        #expect(node(f)?.progress == nil)
        #expect(f.store.nextProgressWake == nil)
    }

    @Test func closingTheSplitClearsItsOverlaysProgress() throws {
        let f = try fixture(split: true)
        let right = overlay(f, pane: .right)
        f.store.reportProgress(running, token: right.progressToken, session: f.session, now: at(0))

        f.store.closeSplit(f.session.id)

        #expect(f.events.progress.last?.reason == "closed")
        #expect(f.events.progress.last?.pane == "overlay-right")
        #expect(node(f)?.progress == nil)
    }

    @Test func promotionClearsTheExitedPanesOverlayAndKeepsTheSurvivorsAsLeft() throws {
        let f = try fixture(split: true)
        let left = overlay(f, pane: .left), right = overlay(f, pane: .right)
        f.store.reportProgress(running, token: left.progressToken, session: f.session, now: at(0))
        f.store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: right.progressToken, session: f.session, now: at(0))

        _ = f.store.closePrimaryPane(f.session.id)

        let cleared = try #require(f.events.progress.last)
        #expect(cleared.reason == "closed")
        #expect(cleared.pane == "overlay-left")
        #expect(node(f)?.progress == [ControlPaneProgress(pane: "overlay-left", state: "pause", percent: nil)])
        #expect(f.store.shownProgress(of: f.session)?.pane == .overlayLeft)
    }

    @Test func aRespawnedParentClearsItsPaneOverlaysProgress() throws {
        let f = try fixture()
        _ = try f.store.addCompanion(to: f.session.id).get()
        let pane = overlay(f, pane: .left)
        f.store.reportProgress(running, token: pane.progressToken, session: f.session, now: at(0))

        #expect(f.store.closePrimaryPane(f.session.id) == .respawned)

        #expect(f.events.progress.last?.reason == "closed")
        #expect(f.events.progress.last?.pane == "overlay-left")
        #expect(node(f)?.progress == nil)
    }
}
