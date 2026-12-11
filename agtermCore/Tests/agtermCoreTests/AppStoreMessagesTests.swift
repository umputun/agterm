import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreMessagesTests {
    private struct Fixture {
        let store: AppStore
        let work: Workspace
        let session: Session
    }

    private final class DaemonLeaders {
        var pids: [UUID: Int32] = [:]
        var states: [UUID: DaemonProbe] = [:]
    }

    private func fixture(split: Bool = false, scratch: Bool = false, leaders: DaemonLeaders? = nil) throws -> Fixture {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil,
                             daemonProbe: leaders.map { leaders in { leaders.states[$0] ?? leaders.pids[$0].map(DaemonProbe.running) ?? .absent } })
        let work = store.addWorkspace(name: "work")
        _ = store.addWorkspace(name: "other")
        let session = try #require(store.addSession(toWorkspace: work.id, cwd: "/w"))
        session.surface = SpySurface(paneToken: session.paneIdentity.uuidString)
        if split {
            store.setSplitVisibility(session.id, shown: true)
            let splitID = try #require(session.splitPaneIdentity)
            session.splitSurface = SpySurface(paneToken: splitID.uuidString)
        }
        if scratch { session.scratchSurface = SpySurface(paneToken: UUID().uuidString) }
        return Fixture(store: store, work: work, session: session)
    }

    private func panes(of session: Session) -> [UUID] {
        [session.paneIdentity] + [session.splitPaneIdentity].compactMap { $0 }
            + [session.scratchSurface?.paneToken].compactMap { $0.flatMap(UUID.init(uuidString:)) }
    }

    private func deliver(to panes: [UUID]) throws {
        _ = try MessageBus.shared.send("hi", from: nil, to: panes.map { MessageRecipient(pane: $0, address: "S:\($0)") }, now: 1)
    }

    private func pending(_ panes: [UUID]) -> [Int] { panes.map { MessageBus.shared.pending(for: $0) } }

    @Test func closingThePrimaryKeepsThePromotedSurvivorsMail() throws {
        let f = try fixture(split: true)
        let (main, split) = (f.session.paneIdentity, try #require(f.session.splitPaneIdentity))
        try deliver(to: [main, split])

        #expect(f.store.closePrimaryPane(f.session.id) == .promoted)

        #expect(f.session.paneIdentity == split)
        #expect(pending([main, split]) == [0, 1])
        MessageBus.shared.dispose(pane: split)
    }

    @Test func aRoleOrAPaneIDResolvesToTheLivePane() throws {
        let f = try fixture(split: true, scratch: true)
        let split = try #require(f.session.splitPaneIdentity)
        let scratch = try #require(f.session.scratchSurface.flatMap { UUID(uuidString: $0.paneToken) })
        let canonical = { MessageAddress.canonical(session: f.session.id, pane: $0) }

        #expect(f.store.messageRecipient(session: f.session.id, pane: .role(.left))
            == MessageRecipient(pane: f.session.paneIdentity, address: canonical(f.session.paneIdentity)))
        #expect(f.store.messageRecipient(session: f.session.id, pane: .role(.right))?.pane == split)
        #expect(f.store.messageRecipient(session: f.session.id, pane: .role(.scratch))?.pane == scratch)
        #expect(f.store.messageRecipient(session: f.session.id, pane: .id(split)) == MessageRecipient(pane: split, address: canonical(split)))
    }

    @Test func aPaneThatIsNotLiveInThatSessionDoesNotResolve() throws {
        let f = try fixture()
        let other = try #require(f.store.addSession(toWorkspace: f.work.id, cwd: "/o"))
        other.surface = SpySurface(paneToken: other.paneIdentity.uuidString)

        f.store.setSplitVisibility(f.session.id, shown: true)
        let hiddenSinceLaunch = try #require(f.session.splitPaneIdentity)
        #expect(f.store.messageRecipient(session: f.session.id, pane: .id(hiddenSinceLaunch)) == nil)
        #expect(f.store.messageRecipient(session: f.session.id, pane: .role(.right)) == nil)
        #expect(f.store.messageRecipient(session: f.session.id, pane: .id(other.paneIdentity)) == nil)
        #expect(f.store.messageRecipient(session: f.session.id, pane: .role(.scratch)) == nil)

        (f.session.surface as? SpySurface)?.isRealized = false
        #expect(f.store.messageRecipient(session: f.session.id, pane: .role(.left)) == nil)
    }

    @Test(arguments: [(DaemonProbe.running(leader: 100), true, true, 1), (.running(leader: 200), true, true, 0), (.unknown, true, false, 1),
                      (.absent, true, false, 0), (.running(leader: 100), false, true, 0)])
    func aSurfaceThatAppearsKeepsTheMailOnlyOnTheSameDaemon(probe: DaemonProbe, backedByZmx: Bool, resolves: Bool, kept: Int) throws {
        let leaders = DaemonLeaders()
        let f = try fixture(leaders: leaders)
        f.store.setSplitVisibility(f.session.id, shown: true)
        let split = try #require(f.session.splitPaneIdentity)
        leaders.pids[split] = 100
        #expect(f.store.messageRecipient(session: f.session.id, pane: .id(split)) != nil)
        try deliver(to: [split])

        leaders.states[split] = probe
        f.session.splitSurface = SpySurface(paneToken: split.uuidString, backedByZmx: backedByZmx)

        #expect((f.store.messageRecipient(session: f.session.id, pane: .id(split)) != nil) == resolves)
        #expect(MessageBus.shared.pending(for: split) == kept)
        #expect((f.store.messageRecipient(session: f.session.id, pane: .id(split)) != nil) == resolves)
        disposeMailboxes([split])
    }

    private func disposeMailboxes(_ panes: [UUID]) { panes.forEach { MessageBus.shared.dispose(pane: $0) } }
}
