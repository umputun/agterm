import Foundation
import Testing
@testable import agtermCore

@MainActor
struct CatalogProjectionTests {
    private let projection = CatalogProjection(endpoint: ControlZmxEndpoint(executable: "/bin/zmx", socketDirectory: "/tmp/zmx"),
                                               mail: { _ in nil })
    private let store = makeStore()
    private let origin = OriginCatalogProjection()

    private func workspace(_ name: String = "work") -> Workspace { store.addWorkspace(name: name) }

    private func terminal(in workspace: Workspace, split: Bool = false, shown: Bool = true) throws -> Session {
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/w"))
        if split {
            session.hasSplit = true
            session.isSplit = shown
            session.splitPaneIdentity = UUID()
        }
        return session
    }

    private func rows() -> [CatalogSession] { origin.workspaces(of: store, projection: projection).flatMap(\.sessions) }

    private func row(_ session: Session) -> CatalogSession? { rows().first { $0.id == session.id } }

    private func held(_ row: CatalogSession?) -> [Bool] { row?.panes.map { $0.held == true } ?? [] }

    @Test func aQuestionTooBigForOneFrameLosesItsContextThenItself() throws {
        let session = projection.session(try terminal(in: workspace()), scratch: nil)
        func asked(filler: Int, context: String?) -> CatalogSession {
            var ask = PendingAsk(id: "q", title: "Pick", message: String(repeating: "m", count: filler),
                                 buttons: [ControlAskButton(id: "send", label: "Send")])
            ask.context = context
            var row = session
            row.fields.question = CatalogQuestion(ask, pane: UUID())
            return row
        }
        func frameBytes(_ row: CatalogSession) throws -> Int {
            try CatalogCodec.encode(.delta(epoch: UUID().uuidString, rev: .max, change: .sessionAdded(row, workspace: UUID(), index: .max))).count
        }
        let context = String(repeating: "c", count: PendingAsk.maxContextBytes)
        let room = CatalogCodec.maxFrameBytes - (try frameBytes(asked(filler: 0, context: nil)))

        let small = asked(filler: 0, context: context)
        #expect(CatalogProjection.fitting(small) == small)
        let tight = CatalogProjection.fitting(asked(filler: room - 1000, context: context))
        #expect(tight.fields.question != nil)
        #expect(tight.fields.question?.context == nil)
        #expect(CatalogProjection.fitting(asked(filler: room + 10, context: nil)).fields.question == nil)
        #expect(try frameBytes(asked(filler: room - 20, context: nil)) < CatalogCodec.maxFrameBytes)
        #expect(CatalogProjection.fitting(asked(filler: room - 20, context: nil)).fields.question == nil)
    }

    @Test func aHeldPrimaryBesideARunningSplitKeepsBothInOriginOrder() throws {
        let session = try terminal(in: workspace(), split: true)
        let split = try #require(session.splitPaneIdentity)
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity, split])
        _ = rows()

        origin.evidence = CatalogPaneEvidence(running: [split])

        let listed = try #require(row(session))
        #expect(listed.fields.lifecycle == .live)
        #expect(listed.fields.primary == session.paneIdentity)
        #expect(listed.panes.map(\.identity) == [session.paneIdentity, split])
        #expect(held(listed) == [true, false])
    }

    @Test func aRowAttachedFromAnotherHostIsLeftOut() throws {
        let work = workspace()
        let attached = try #require(store.addSession(toWorkspace: work.id, cwd: "/r", remoteHost: "box", remoteSessionID: "s1"))
        origin.evidence = CatalogPaneEvidence(running: [attached.paneIdentity])

        #expect(row(attached) == nil)
    }

    @Test func aReadBegunBeforeARestartConfirmedAPaneStillListsItRunning() {
        var confirmations = OriginConfirmations()
        let began = ContinuousClock.now
        let pane = UUID()
        let empty = ZmxInventory.join(observed: [], claims: [], inventoryComplete: true)
        confirmations.confirm(pane, at: began.advanced(by: .milliseconds(5)))

        #expect(confirmations.applied(readBegan: began, inventory: empty) == [pane])
        #expect(confirmations.applied(readBegan: began.advanced(by: .milliseconds(10)), inventory: empty).isEmpty)
        #expect(confirmations.applied(readBegan: began, inventory: empty).isEmpty, "a read that covered the confirmation retires it")
    }
}
