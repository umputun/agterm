import Foundation
import Observation
import Testing
@testable import agtermCore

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

    @Test func tickExpiresAfterTheLifetime() throws {
        let f = try fixture()
        f.store.reportProgress(running, token: f.left, session: f.session, now: at(0))
        #expect(f.store.nextProgressWake == at(15))

        f.store.tickProgress(now: at(15))
        #expect(f.events.progress.last?.reason == "expired")
        #expect(f.store.shownProgress(of: f.session) == nil)
        #expect(f.store.nextProgressWake == nil)
    }
}
