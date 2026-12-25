import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreAttachedRestoreTests {
    private func relaunched(_ store: AppStore) -> AppStore {
        let restored = makeStore()
        restored.restore(from: store.snapshot(), launchRestore: true)
        return restored
    }

    @Test func aRelaunchPutsAnAttachedRowBackInPlaceAttachingWithoutTheLead() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let first = try #require(store.addSession(toWorkspace: work.id, cwd: "/first"))
        let row = try addAttachedRow(to: store, workspace: work.id, split: true)
        let last = try #require(store.addSession(toWorkspace: work.id, cwd: "/last"))

        let restored = relaunched(store)

        #expect(restored.workspaces[0].sessions.map(\.id) == [first.id, row.id, last.id])
        let back = try #require(restored.session(withID: row.id))
        #expect(back.remoteHost == "box")
        #expect(back.remoteSessionID == "o1")
        #expect(back.remotePresentation?.binding == row.remotePresentation?.binding)
        #expect(back.awaitsOriginCheck)
        #expect(back.effectiveCwd == "/a")
        #expect(!back.ended)
        #expect(back.commandWait)
        #expect(back.initialCommand != nil)
        #expect(back.initialCommand != RemoteSession.endedCommand(host: "box"))
        #expect(back.hasSplit)
        #expect(back.splitPaneIdentity == row.splitPaneIdentity)
        for line in [back.initialCommand, back.splitInitialCommand] {
            #expect(line?.contains("until [ -e") == true, "it would create a daemon its origin has not started")
        }
        #expect(ZmxLeadBook.shared.states[back.paneIdentity]?.attachment.claim == false)
        #expect(ZmxLeadBook.shared.states[try #require(back.splitPaneIdentity)]?.attachment.claim == false)
    }

    @Test func aRelaunchReclaimsTheLeadOnlyWhereThePaneLedWhenSaved() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let row = try addAttachedRow(to: store, workspace: work.id, split: true)
        let split = try #require(row.splitPaneIdentity)
        let led = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(led, pane: row.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try #require(ZmxLeadNotice(title: "zmx-role;\(led.nonce):leader:1")), pane: row.paneIdentity)
        let followed = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(followed, pane: split)
        _ = ZmxLeadBook.shared.apply(try #require(ZmxLeadNotice(title: "zmx-role;\(followed.nonce):follower:1")), pane: split)

        let restored = relaunched(store)

        let back = try #require(restored.session(withID: row.id))
        let primary = try #require(ZmxLeadBook.shared.states[back.paneIdentity]?.attachment)
        #expect(!primary.claim)
        #expect(primary.reclaim == led.nonce)
        #expect(back.initialCommand?.contains("\(ZmxLeadAttachment.reclaimVariable)=\(led.nonce)") == true)
        let right = try #require(ZmxLeadBook.shared.states[split]?.attachment)
        #expect(!right.claim)
        #expect(right.reclaim == nil)
        #expect(back.splitInitialCommand?.contains(ZmxLeadAttachment.reclaimVariable) == false)
    }

    // a row saved with this Mac's home kept that folder's name, since nothing replaced it with the origin's
    @Test func anOriginCheckRepairsARowSavedWithThisMacsHome() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let row = try addAttachedRow(to: store, workspace: work.id, cwd: NSHomeDirectory())
        let restored = relaunched(store)
        let back = try #require(restored.session(withID: row.id))

        restored.adoptOriginCwd("/far/agterm", forSession: row.id)

        #expect(back.effectiveCwd == "/far/agterm")
        #expect(back.displayName == "agterm")
    }

    @Test func aFileWithoutAttachedRowsOrWithAnUnreadableListStillRestoresItsSessions() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        _ = try addAttachedRow(to: store, workspace: work.id)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(store.snapshot().workspaces[0]))
            as? [String: Any])

        object["attached"] = nil
        let old = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        object["attached"] = "garbage"
        let broken = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONSerialization.data(withJSONObject: object))

        #expect(old.attached == nil)
        #expect(old.sessions.map(\.id) == [local.id])
        #expect(broken.attached == nil)
        #expect(broken.sessions.map(\.id) == [local.id])
    }
}
