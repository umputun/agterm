import Foundation
import Observation
import Testing
@testable import agtermCore

private final class Flag: @unchecked Sendable {
    private(set) var isSet = false
    func set() { isSet = true }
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

    private func fixture(split: Bool = false, scratch: Bool = false) throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let events = DraftCollector()
        let store = AppStore(persistence: PersistenceStore(directory: dir), controlEventSink: { events.items.append($0) })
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
        #expect(f.store.shownProgress(of: f.session)?.pane == .right)
    }

    @Test(arguments: [
        (StatusPane.left, PaneProgress(state: .set, percent: 42), "left: 42%"),
        (.right, PaneProgress(state: .error, percent: nil), "right: error"),
        (.right, PaneProgress(state: .error, percent: 30), "right: error 30%"),
        (.left, PaneProgress(state: .pause, percent: nil), "left: paused"),
        (.left, PaneProgress(state: .pause, percent: 70), "left: paused 70%"),
        (.scratch, PaneProgress(state: .indeterminate, percent: nil), "scratch: in progress"),
    ] as [(StatusPane, PaneProgress, String)])
    func shownProgressLabelNamesPaneAndState(pane: StatusPane, progress: PaneProgress, label: String) {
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
}
