import Foundation
import Testing
@testable import agtermCore

@MainActor
struct OverlayReplicaTests {
    let store = AppStore(persistence: PersistenceStore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")))

    @Test func onlyAnOverlaySurfaceShowingAReplicaJobRunsOnTheOrigin() throws {
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", remoteHost: "buildbox"))
        store.toggleSplit(session.id)
        #expect(store.openOverlay(session.id, command: "ssh buildbox run-job j"))
        #expect(store.openPaneOverlay(session.id, pane: .right, command: "less log") == nil)
        let full = SpySurface(), pane = SpySurface()
        session.overlaySurface = full
        session.setPaneOverlaySurface(pane, pane: .right)
        #expect(!session.overlayRunsOnOrigin(full))

        session.setOverlayReplica(OverlayReplica(job: "j"), pane: nil)

        #expect(session.overlayRunsOnOrigin(full))
        #expect(!session.overlayRunsOnOrigin(pane))
        session.setOverlayReplica(OverlayReplica(job: "k"), pane: .right)
        #expect(session.overlayRunsOnOrigin(pane))
        #expect(!session.overlayRunsOnOrigin(SpySurface()))
    }

    private func replicaSession() throws -> Session {
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", remoteHost: "buildbox"))
        store.toggleSplit(session.id)
        return session
    }

    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1000 + seconds) }

    private func update(_ job: String, remaining: Double = 15) -> PresentationJobProgress {
        PresentationJobProgress(job: job, state: "set", percent: 42, remaining: remaining)
    }

    @Test(arguments: [nil, .left, .right] as [OverlayPane?])
    func aJobWriteReachesTheSurfaceShowingTheJobInItsSlot(pane: OverlayPane?) throws {
        let session = try replicaSession()
        let surface = SpySurface(), other = SpySurface()
        if let pane {
            #expect(store.openPaneOverlay(session.id, pane: pane, command: "ssh buildbox run-job j") == nil)
            session.setPaneOverlaySurface(surface, pane: pane)
        } else {
            #expect(store.openOverlay(session.id, command: "ssh buildbox run-job j"))
            session.overlaySurface = surface
        }
        session.setOverlayReplica(OverlayReplica(job: "j"), pane: pane)
        #expect(store.openPaneOverlay(session.id, pane: pane == .left ? .right : .left, command: "less log") == nil)
        session.setPaneOverlaySurface(other, pane: pane == .left ? .right : .left)

        store.applyRemoteJobProgress(update("j"), forSession: session.id, now: at(0))
        #expect(store.progressBook.current(surface.progressToken)?.progress == PaneProgress(state: .set, percent: 42))

        store.applyRemoteJobProgress(PresentationJobProgress(job: "k", state: nil, percent: nil, remaining: 0), forSession: session.id, now: at(1))
        #expect(store.progressBook.current(surface.progressToken)?.progress == PaneProgress(state: .set, percent: 42))
        #expect(store.progressBook.current(other.progressToken) == nil)
        store.applyRemoteJobProgress(PresentationJobProgress(job: "j", state: nil, percent: nil, remaining: 0), forSession: session.id, now: at(1))
        #expect(store.progressBook.current(surface.progressToken) == nil)
    }

    @Test(arguments: [(false, false, 15.0), (true, true, 15.0), (true, false, 0.0)])
    func aJobWriteIsDroppedByASurfaceThatCannotTakeIt(realized: Bool, held: Bool, remaining: Double) throws {
        let session = try replicaSession()
        let surface = SpySurface()
        surface.isRealized = realized
        surface.childExitHeld = held
        #expect(store.openOverlay(session.id, command: "ssh buildbox run-job j"))
        session.overlaySurface = surface
        session.setOverlayReplica(OverlayReplica(job: "j"), pane: nil)

        store.applyRemoteJobProgress(update("j", remaining: remaining), forSession: session.id, now: at(0))

        #expect(store.progressBook.current(surface.progressToken) == nil)
    }

    @Test func aJobWriteLivesItsRemainingTimeCappedAtTheLocalLifetime() throws {
        let session = try replicaSession()
        let surface = SpySurface()
        #expect(store.openOverlay(session.id, command: "ssh buildbox run-job j"))
        session.overlaySurface = surface
        session.setOverlayReplica(OverlayReplica(job: "j"), pane: nil)

        store.applyRemoteJobProgress(update("j", remaining: 60), forSession: session.id, now: at(0))

        #expect(store.progressBook.current(surface.progressToken)?.deadline == at(ProgressBook.lifetime))
    }
}
