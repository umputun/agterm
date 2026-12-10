import Foundation
import Testing
@testable import agtermCore

/// Control-character sanitizing on every store arm whose value reaches a `{AGT_*}` custom-command
/// token (#347); see TerminalText.
@MainActor
struct AppStoreNameSanitizeTests {
    @Test func addSessionStripsInteriorControlCharactersFromNameAndCwd() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try! #require(store.addSession(toWorkspace: ws.id,
                                                     cwd: "/work\ntouch /tmp/pwned",
                                                     name: "demo\ntouch /tmp/pwned"))
        #expect(session.customName == "demotouch /tmp/pwned")
        #expect(session.initialCwd == "/worktouch /tmp/pwned")
        #expect(session.effectiveCwd == "/worktouch /tmp/pwned")
    }

    @Test func listSubtitleDropsTheWorkspaceForARootSession() throws {
        let store = makeStore()
        store.ensureRoot()
        let first = store.addWorkspace(name: "dev")
        let named = try #require(store.addSession(toWorkspace: first.id, cwd: "/a"))
        let root = try #require(store.rootWorkspace)
        let top = try #require(store.addSession(toWorkspace: root.id, cwd: "/b"))

        #expect(store.listSubtitle(forSession: named.id, detail: "~/a") == "dev · ~/a")
        #expect(store.listSubtitle(forSession: top.id, detail: "~/b") == "~/b")
    }

    @Test func listLabelNamesACompanionAfterItsParent() throws {
        let g = try CompanionGroup()
        g.store.renameSession(g.parent.id, to: "api")
        g.store.renameSession(g.first.id, to: "logs")

        #expect(g.store.listLabel(for: g.parent) == "api")
        #expect(g.store.listLabel(for: g.first) == "api › logs")
        #expect(g.store.listLabel(for: g.after) == g.after.displayName)

        g.store.renameSession(g.parent.id, to: "web")
        #expect(g.store.listLabel(for: g.first) == "web › logs")
    }

    @Test func listOrderKeepsEachGroupTogetherUnderIdenticallyNamedParents() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let zeta = try #require(store.addSession(toWorkspace: work.id, cwd: "/z", name: "zeta"))
        let first = try #require(store.addSession(toWorkspace: work.id, cwd: "/a", name: "api"))
        let second = try #require(store.addSession(toWorkspace: work.id, cwd: "/b", name: "api"))
        let firstChild = try store.addCompanion(to: first.id, options: CompanionOptions(name: "zz")).get()
        let secondChild = try store.addCompanion(to: second.id, options: CompanionOptions(name: "aa")).get()

        let order = store.listOrdered(store.workspaces[0].sessions).map(\.id)

        #expect(order == [first.id, firstChild.id, second.id, secondChild.id, zeta.id])
    }

    @Test func aCompanionListedAheadOfItsParentStillFollowsIt() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let first = try #require(store.addSession(toWorkspace: work.id, cwd: "/a", name: "api"))
        let second = try #require(store.addSession(toWorkspace: work.id, cwd: "/b", name: "api"))
        let firstChild = try store.addCompanion(to: first.id, options: CompanionOptions(name: "a")).get()
        let secondChild = try store.addCompanion(to: second.id, options: CompanionOptions(name: "b")).get()

        let order = store.listOrdered([firstChild, first, second, secondChild]).map(\.id)

        #expect(order == [first.id, firstChild.id, second.id, secondChild.id])
    }

    @Test func aCompanionListedWithoutItsParentSortsOnItsOwnLabel() throws {
        let g = try CompanionGroup()
        g.store.renameSession(g.parent.id, to: "m")
        g.store.renameSession(g.after.id, to: "a")
        g.store.renameSession(g.first.id, to: "c")

        #expect(g.store.listOrdered([g.first, g.after]).map(\.id) == [g.after.id, g.first.id])
    }

    @Test func renameSessionStripsInteriorControlCharacters() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.renameSession(session.id, to: "  demo\ntouch /tmp/pwned  ")
        #expect(session.customName == "demotouch /tmp/pwned")
    }

    @Test func addWorkspaceStripsInteriorControlCharacters() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "prod\ntouch /tmp/pwned")
        #expect(ws.name == "prodtouch /tmp/pwned")
    }

    @Test func renameWorkspaceStripsInteriorControlCharacters() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        store.renameWorkspace(ws.id, to: "prod\ntouch /tmp/pwned")
        #expect(store.workspaces[0].name == "prodtouch /tmp/pwned")
    }

    @Test func workspaceNamedSanitizesTheNeedle() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "prod\ntouch /tmp/pwned")
        #expect(store.workspace(named: "prod\ntouch /tmp/pwned")?.id == ws.id)
    }

    @Test func ensureWorkspaceWithControlCharacterNameStaysIdempotent() {
        let store = makeStore()
        let first = try! #require(store.ensureWorkspace(named: "prod\ntouch /tmp/pwned"))
        let second = try! #require(store.ensureWorkspace(named: "prod\ntouch /tmp/pwned"))
        #expect(second.id == first.id)
        #expect(store.workspaces.filter { $0.name == "prodtouch /tmp/pwned" }.count == 1)
        // blank gate runs after sanitizing, so a control-char-only name is nil, not a new empty workspace.
        #expect(store.ensureWorkspace(named: "\u{07}") == nil)
    }

    @Test func workspaceNameTreatsABlankAsAbsent() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        #expect(store.workspaceName(ws.id) == "work")
        // renameWorkspace rejects blank; AppStore+PendingClose rebuilds from a snapshot without that gate.
        store.workspaces[0].name = "   "
        #expect(store.workspaceName(ws.id) == nil)
    }

    @Test func aRenamePublishesTheManualNameOnlyWhenItChanges() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let sink = NameSink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [PresentationHub.nameKind], mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id) }

        store.renameSession(session.id, to: "api")
        store.renameSession(session.id, to: " api ")
        store.renameSession(session.id, to: "")

        #expect(sink.names == ["", "api", ""])
    }

    // regression: a name past the frame cap made every snapshot unencodable, so the stream could never come up
    @Test func aNameTooLargeForAFrameStillTravels() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let sink = NameSink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [PresentationHub.nameKind], mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id) }

        store.renameSession(session.id, to: String(repeating: "é", count: 300_000))
        let snapshot = store.presentationSnapshot(forSession: session.id)

        #expect(try !PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .snapshot(snapshot))).isEmpty)
        #expect(snapshot.name?.unicodeScalars.count == PresentationRename.maxNameScalars)
        #expect(sink.names.last?.unicodeScalars.count == PresentationRename.maxNameScalars)
        #expect(session.customName?.count == 300_000)
    }

    @Test func theSnapshotCarriesTheManualNameOrNone() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))

        #expect(store.presentationSnapshot(forSession: session.id).name == "")
        store.renameSession(session.id, to: "api")
        #expect(store.presentationSnapshot(forSession: session.id).name == "api")
    }

    @Test func aPresenterRenameAnswersWithTheCanonicalName() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo", name: "api"))

        let renamed = store.applyPresenterRename(PresentationRename(id: 1, name: "  web\u{7} "), forSession: session.id)
        let same = store.applyPresenterRename(PresentationRename(id: 2, name: "web"), forSession: session.id)
        let cleared = store.applyPresenterRename(PresentationRename(id: 3, name: " "), forSession: session.id)
        let gone = store.applyPresenterRename(PresentationRename(id: 4, name: "x"), forSession: UUID())

        #expect(renamed == PresentationRenameResult(id: 1, name: "web"))
        #expect(same == PresentationRenameResult(id: 2, name: "web"))
        #expect(cleared == PresentationRenameResult(id: 3, name: ""))
        #expect(gone == PresentationRenameResult(id: 4, error: RenameError.closing))
        #expect(session.customName == nil)
    }

    final class NameSink: PresentationSink {
        var names: [String] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            switch frame.body {
            case .snapshot(let snapshot): names.append(snapshot.name ?? "nil")
            case .name(let name): names.append(name)
            default: break
            }
            return true
        }
        func close(_ reason: PresentationHub.CloseReason) {}
    }
}
