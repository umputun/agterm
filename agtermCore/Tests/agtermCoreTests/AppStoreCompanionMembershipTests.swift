import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreCompanionMembershipTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var companionFrames: [PresentationCompanions] {
            frames.compactMap { if case .companions(let companions) = $0.body { companions } else { nil } }
        }

        var lastSnooze: SnoozeWire? {
            frames.reduce(nil) { last, frame in
                switch frame.body {
                case .snapshot(let snapshot): return snapshot.snooze
                case .snooze(let snooze): return snooze
                default: return last
                }
            }
        }

        var last: PresentationCompanions? {
            frames.reduce(nil) { last, frame in
                switch frame.body {
                case .snapshot(let snapshot): return snapshot.companions
                case .companions(let companions): return companions
                default: return last
                }
            }
        }
    }

    let hub = PresentationHub(staleTimeout: 30)

    private func origin(headless: Bool = false) throws -> (store: AppStore, workspace: UUID, parent: Session) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil, headless: headless)
        store.presentationHub = hub
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        return (store, workspace.id, parent)
    }

    @discardableResult
    private func viewer(of session: Session, in store: AppStore, kinds: [String] = [PresentationHub.companionsKind]) throws -> Sink {
        let sink = Sink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: kinds, mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id) }
        return sink
    }

    private func nextMainTurn() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    private func members(_ sessions: [Session]) -> PresentationCompanions {
        PresentationCompanions(members: sessions.map {
            PresentationCompanions.Member(id: $0.id, kind: $0.content == .page ? .page : .terminal)
        })
    }

    @Test func anAttachedViewerFollowsTheSessionsSnoozeUntilItsClear() async throws {
        let (store, _, parent) = try origin()
        let sink = try viewer(of: parent, in: store, kinds: [PresentationHub.snoozeKind])
        let until = Date().addingTimeInterval(3600)

        #expect(store.snooze([parent.id], until: until, mode: .quiet))
        await nextMainTurn()
        #expect(sink.lastSnooze == SnoozeWire(until: until.timeIntervalSince1970, mode: SnoozeWakeMode.quiet.rawValue, parentShowing: false))

        #expect(store.unsnooze([parent.id]))
        await nextMainTurn()
        #expect(sink.lastSnooze == SnoozeWire(parentShowing: false))
    }

    @Test func aSoftCloseRemovesTheMemberUndoBringsItBackAndFinalizingSendsNothingMore() async throws {
        let (store, _, parent) = try origin()
        let kept = try store.addCompanion(to: parent.id).get()
        let closed = try store.addCompanion(to: parent.id).get()
        let sink = try viewer(of: parent, in: store)

        #expect(store.softCloseSession(closed.id))
        await nextMainTurn()
        #expect(sink.companionFrames == [members([kept])])

        #expect(store.undoPendingClose())
        await nextMainTurn()
        #expect(sink.companionFrames == [members([kept]), members([kept, closed])])

        #expect(store.softCloseSession(closed.id))
        await nextMainTurn()
        store.finalizeAllPendingCloses()
        await nextMainTurn()
        #expect(sink.companionFrames == [members([kept]), members([kept, closed]), members([kept])])
    }
}
