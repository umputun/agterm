import Foundation
import Testing
@testable import agtermCore

@MainActor
final class CatalogPublisherTests {
    private let store = makeStore()
    private let origin = OriginCatalogProjection()
    private let projection = CatalogProjection(endpoint: CatalogFixture.endpoint, mail: { _ in nil })
    private var queued: [@MainActor () -> Void] = []
    private var recent: [ControlRecentItem] = []
    private lazy var hub = CatalogHub(epoch: "e1", staleTimeout: 30) { [unowned self] in
        CatalogSnapshot(epoch: "", rev: 0, catalogID: CatalogFixture.catalog, versions: CatalogFixture.versions,
                        workspaces: origin.workspaces(of: store, projection: projection), recent: recent)
    }
    private lazy var publisher = CatalogPublisher(hub: hub) { [unowned self] work in queued.append(work) }
    private let session: Session

    init() throws {
        let workspace = store.addWorkspace(name: "work")
        session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/w"))
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity])
        publisher.publish()
    }

    private func settle() async {
        for _ in 0..<200 where queued.isEmpty { await Task.yield() }
    }

    private func flush() {
        let work = queued
        queued.removeAll()
        for item in work { item() }
    }

    private func publishes(_ change: () -> Void) async -> Bool {
        let before = hub.rev
        change()
        await settle()
        flush()
        return hub.rev > before
    }

    @Test func aWatchedPublisherTracksOnlyWhileItHasASubscriber() async throws {
        let watched = CatalogPublisher(hub: hub, whileWatched: true) { [unowned self] work in queued.append(work) }
        let before = hub.rev
        session.currentCwd = "/unwatched"
        await settle()
        queued.removeAll()
        watched.publish()
        #expect(hub.rev == before)

        let sink = Sink()
        let id = try hub.subscribe(hello: CatalogHello(version: 1), sink: sink, versions: CatalogFixture.versions)
        watched.publish()
        #expect(await publishes { session.currentCwd = "/watched" })

        hub.unsubscribe(id)
        let rev = hub.rev
        session.currentCwd = "/left"
        await settle()
        flush()
        #expect(hub.rev == rev)
    }

    private final class Sink: CatalogSink {
        func offer(_: CatalogFrame) -> Bool { true }
        func close(_: CatalogHub.CloseReason) {}
    }
}
