import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreProgressMirrorTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var progress: [PresentationProgress] { frames.compactMap { if case .progress(let progress) = $0.body { progress } else { nil } } }
    }

    let originA = UUID()
    let originB = UUID()
    let lines = RecordingAttachLines()
    let origin = RemoteBinding.Origin(host: "origin", endpoint: ControlZmxEndpoint(executable: "/a/zmx", socketDirectory: "/tmp/z"),
                                      sessionName: "work")

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1000 + seconds) }

    private func write(_ store: AppStore, _ session: Session, _ report: ProgressReport, pane: TerminalZoomSurface = .primary,
                       at now: Date) -> Result<TerminalZoomSurface, ProgressWriteRefusal> {
        store.writeProgress(ControlProgressWrite(report: report, pane: pane), session: session, now: now)
    }

    private func originSession(split: Bool = false) throws -> (AppStore, Session, Sink) {
        let store = makeStore()
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        session.surface = SpySurface(paneToken: session.paneIdentity.uuidString)
        if split {
            store.setSplitVisibility(session.id, shown: true)
            session.splitSurface = SpySurface(paneToken: try #require(session.splitPaneIdentity).uuidString)
        }
        let sink = Sink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror),
                          sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        return (store, session, sink)
    }

    private func viewerRow(split: Bool = false) throws -> (AppStore, Session) {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let row = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", remoteHost: "origin"))
        var daemons = [row.paneIdentity: ZmxSupport.daemonName(for: originA)]
        if split {
            store.toggleSplit(row.id)
            daemons[try #require(row.splitPaneIdentity)] = ZmxSupport.daemonName(for: originB)
        }
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: daemons, presentationVersion: 1, origin: origin),
                         forSession: row.id)
        return (store, row)
    }

    private func bar(_ store: AppStore, _ session: Session) -> [ControlPaneProgress]? {
        store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }?.progress
    }

    private func mirrored(_ pane: UUID, _ state: String?, _ percent: Int? = nil, remaining: Double = 15) -> PresentationProgress {
        PresentationProgress(pane: pane, state: state, percent: percent, remaining: remaining)
    }

    @Test func aWriteToAPaneSendsTheEntryItLeftUnderThePanesIdentity() throws {
        let (store, session, sink) = try originSession(split: true)
        let split = try #require(session.splitPaneIdentity)

        _ = write(store, session, .update(PaneProgress(state: .set, percent: 42)), at: at(0))
        _ = write(store, session, .update(PaneProgress(state: .pause, percent: nil)), pane: .split, at: at(0))

        #expect(sink.progress == [mirrored(session.paneIdentity, "set", 42), mirrored(split, "pause")])
    }

    @Test func aSameValueRefreshAndAQueuedPercentEachSendAFrame() throws {
        let (store, session, sink) = try originSession()

        _ = write(store, session, .update(PaneProgress(state: .set, percent: 42)), at: at(0))
        _ = write(store, session, .update(PaneProgress(state: .set, percent: 42)), at: at(0.02))
        _ = write(store, session, .update(PaneProgress(state: .set, percent: 60)), at: at(0.05))

        #expect(sink.progress == [mirrored(session.paneIdentity, "set", 42), mirrored(session.paneIdentity, "set", 42),
                                  mirrored(session.paneIdentity, "set", 60)])
        #expect(bar(store, session) == [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    @Test func aClearSendsAClearEvenWithNothingHeld() throws {
        let (store, session, sink) = try originSession()

        #expect(write(store, session, .remove, at: at(0)) == .success(.primary))

        #expect(sink.progress == [mirrored(session.paneIdentity, nil, remaining: 0)])
    }

    @Test func anOverlayWriteStaysLocal() throws {
        let (store, session, sink) = try originSession()
        #expect(store.openOverlay(session.id, command: "build", sizePercent: nil))
        session.overlaySurface = SpySurface()

        #expect(write(store, session, .update(PaneProgress(state: .set, percent: 42)), pane: .overlay, at: at(0)) == .success(.overlay))

        #expect(sink.progress.isEmpty)
    }

    @Test(arguments: [true, false])
    func aScratchWriteTravelsOnlyUnderItsDaemon(live: Bool) throws {
        let (store, session, sink) = try originSession()
        let daemon = UUID()
        session.scratchDaemon = Session.ScratchDaemon(identity: daemon, shown: true)
        session.scratchSurface = SpySurface(paneToken: live ? daemon.uuidString : UUID().uuidString)

        #expect(write(store, session, .update(PaneProgress(state: .error, percent: nil)), pane: .scratch, at: at(0)) == .success(.scratch))

        #expect(sink.progress == (live ? [mirrored(daemon, "error")] : []))
    }

    @Test func theSnapshotListsEachPaneWithItsRemainingLifetimeWhoeverWroteIt() throws {
        let (store, session, _) = try originSession(split: true)
        let split = try #require(session.splitPaneIdentity)
        store.reportProgress(.update(PaneProgress(state: .indeterminate, percent: nil)), token: session.paneIdentity.uuidString,
                             session: session, now: at(0))
        _ = write(store, session, .update(PaneProgress(state: .set, percent: 70)), pane: .split, at: at(5))

        let snapshot = store.presentationSnapshot(forSession: session.id, now: at(10))

        #expect(snapshot.progress == [mirrored(session.paneIdentity, "indeterminate", remaining: 5), mirrored(split, "set", 70, remaining: 10)])
    }

    @Test func aMirroredReportLandsOnTheMappedPaneBeforeItsSurfaceExists() throws {
        let (store, row) = try viewerRow(split: true)

        store.applyRemoteProgress(mirrored(originB, "set", 42), forSession: row.id, now: at(0))

        #expect(row.splitSurface == nil)
        #expect(bar(store, row) == [ControlPaneProgress(pane: "right", state: "set", percent: 42)])
    }

    @Test(arguments: [(60.0, 15.0), (3.0, 3.0)])
    func aMirroredReportLivesItsRemainingTimeCappedAtTheLocalLifetime(remaining: Double, expiry: Double) throws {
        let (store, row) = try viewerRow()
        store.applyRemoteProgress(mirrored(originA, "set", 42, remaining: remaining), forSession: row.id, now: at(0))

        store.tickProgress(now: at(expiry - 0.5))
        #expect(bar(store, row) != nil)
        store.tickProgress(now: at(expiry))
        #expect(bar(store, row) == nil)
    }

    @Test func aPaneWithNoCurrentSlotDropsTheReport() throws {
        let (store, row) = try viewerRow(split: true)
        let closed = try #require(row.splitPaneIdentity)
        store.closeSplit(row.id)

        store.applyRemoteProgress(mirrored(UUID(), "set", 42), forSession: row.id, now: at(0))
        store.applyRemoteProgress(mirrored(originB, "set", 42), forSession: row.id, now: at(0))

        #expect(store.progressBook.current(closed.uuidString) == nil)
        #expect(bar(store, row) == nil)
    }

    @Test(arguments: [("warning", nil, 15.0), ("set", nil, 15.0), ("set", 101, 15.0), ("indeterminate", 5, 15.0), ("pause", nil, 0.0)]
          as [(String, Int?, Double)])
    func anUnreadableReportIsDropped(state: String, percent: Int?, remaining: Double) throws {
        let (store, row) = try viewerRow()

        store.applyRemoteProgress(mirrored(originA, state, percent, remaining: remaining), forSession: row.id, now: at(0))

        #expect(bar(store, row) == nil)
    }

    @Test func aClearRemovesAReportWhoeverWroteIt() throws {
        let (store, row) = try viewerRow()
        store.reportProgress(.update(PaneProgress(state: .pause, percent: nil)), token: row.paneIdentity.uuidString, session: row, now: at(0))

        store.applyRemoteProgress(mirrored(originA, nil, remaining: 0), forSession: row.id, now: at(1))

        #expect(bar(store, row) == nil)
    }

    @Test func anUpdateForATerminalHeldAtItsExitPromptIsDropped() throws {
        let (store, row) = try viewerRow()
        let surface = SpySurface(paneToken: row.paneIdentity.uuidString)
        surface.childExitHeld = true
        row.surface = surface

        store.applyRemoteProgress(mirrored(originA, "set", 42), forSession: row.id, now: at(0))

        #expect(bar(store, row) == nil)
    }

    @Test func theLastReportReceivedWinsOverANewerLocalOne() throws {
        let (store, row) = try viewerRow()
        row.surface = SpySurface(paneToken: row.paneIdentity.uuidString)
        #expect(write(store, row, .update(PaneProgress(state: .set, percent: 70)), at: at(0)) == .success(.primary))

        store.applyRemoteProgress(mirrored(originA, "set", 30), forSession: row.id, now: at(0.5))

        #expect(bar(store, row) == [ControlPaneProgress(pane: "left", state: "set", percent: 30)])
    }

    @Test func theOriginsScratchTakesTheReportUnderThisRowsKeyAndDroppingItClearsIt() throws {
        let (store, row) = try viewerRow()
        let daemon = UUID()
        store.applyRemoteLayout(PresentationLayout(panes: [originA], primary: originA, shown: false, scratch: daemon, scratchShown: false),
                                forSession: row.id, attach: lines)
        let client = try #require(row.originScratchClient)

        store.applyRemoteProgress(mirrored(daemon, "set", 42), forSession: row.id, now: at(0))
        #expect(bar(store, row) == [ControlPaneProgress(pane: "scratch", state: "set", percent: 42)])
        #expect(store.progressBook.current(client.uuidString) != nil)

        store.applyRemoteLayout(PresentationLayout(panes: [originA], primary: originA, shown: false, scratch: nil, scratchShown: false),
                                forSession: row.id, attach: lines)

        #expect(store.progressBook.current(client.uuidString) == nil)
        #expect(bar(store, row) == nil)
    }
}
