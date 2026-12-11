import Foundation
import Testing
@testable import agtermCore

/// `AppStore.duplicateSession` — the store half of the sidebar's "Duplicate Session" row action and the
/// `session.duplicate` control command. The contract under test: same workspace, inserted directly after
/// the source, seeded with the source's LIVE cwd, and carrying over NOTHING else.
@MainActor
struct AppStoreDuplicateTests {
    @Test func duplicateSessionCopiesOnlyTheDirectory() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let source = try! #require(store.addSession(toWorkspace: ws.id, cwd: "/a", command: "ssh host", name: "prod"))
        source.flagged = true
        source.isSplit = true
        source.hasSplit = true
        source.splitPaneIdentity = UUID()
        source.fontSize = 18

        let dupe = try! #require(store.duplicateSession(source.id))

        #expect(dupe.initialCwd == "/a")
        #expect(dupe.customName == nil)
        #expect(dupe.initialCommand == nil)
        #expect(dupe.flagged == false)
        #expect(dupe.isSplit == false)
        #expect(dupe.hasSplit == false)
        #expect(dupe.fontSize == nil)
        #expect(dupe.id != source.id)
        #expect(dupe.paneIdentity != source.paneIdentity)
        #expect(dupe.splitPaneIdentity == nil)
    }
}
