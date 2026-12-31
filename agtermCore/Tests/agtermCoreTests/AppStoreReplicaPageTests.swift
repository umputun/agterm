import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreReplicaPageTests {
    static let remoteLeft = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    static let remoteRight = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    static let origin = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000001")!

    private func attached(split: Bool = true) throws -> (AppStore, Session) {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/tmp", remoteHost: "buildbox"))
        if split { store.toggleSplit(session.id) }
        var daemons = [session.paneIdentity: ZmxSupport.daemonName(for: Self.remoteLeft)]
        if let local = session.splitPaneIdentity { daemons[local] = ZmxSupport.daemonName(for: Self.remoteRight) }
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: daemons, presentationVersion: 1),
                         forSession: session.id)
        return (store, session)
    }

    private func page(_ source: PresentationPageSource = .file(path: "/docs/index.html", grantRoot: "/docs"),
                      id: UUID = AppStoreReplicaPageTests.origin, pane: PresentationPane? = nil, size: Int? = nil,
                      points: OverlayPointSize = OverlayPointSize(), follow: Bool = false) -> PresentationPage {
        PresentationPage(page: id.uuidString, token: "tok", source: source, identity: "index.html", chromeless: false,
                         javascript: true, navigation: true, browse: false, persistent: false, backgroundColor: "#102030",
                         pane: pane, sizePercent: size, points: points, follow: follow)
    }

    // closing a viewer's page companion closed its row, whose release closed its page, which closed the row again
    @Test func aReplicaPageCompanionClosesOnceWithItsPage() throws {
        let (store, parent) = try attached(split: false)
        let row = try store.addReplicaPageCompanion(to: parent.id, page: page(), select: false).get()
        #expect(row.parentID == parent.id && row.content == .page && row.remoteHost == "buildbox")

        let local = try #require(row.htmlOverlay?.id)

        #expect(releases(of: local) { store.closeOverlay(row.id) }.count == 1)

        #expect(store.session(withID: row.id) == nil)
        #expect(store.session(withID: parent.id) != nil)
    }

    private final class Releases { var pairs: [[UUID]] = [] }

    private func releases(of local: UUID, during action: () -> Void) -> [[UUID]] {
        let seen = Releases()
        HtmlOverlayReleases.shared.onReplicaRelease = { if $0 == local { seen.pairs.append([$0, $1]) } }
        defer { HtmlOverlayReleases.shared.onReplicaRelease = nil }
        action()
        return seen.pairs
    }

    @Test(arguments: [("http://127.0.0.1:8792/", true), ("https://example.com/", false)])
    func anOriginTurnsFileDropsOnOnlyForALoopbackPage(_ url: String, _ taken: Bool) throws {
        let (store, session) = try attached()
        var request = page(.url(url))
        (request.chromeless, request.navigation, request.fileDrops) = (true, false, true)

        #expect(store.presentReplicaPage(request, forSession: session.id) == nil)

        #expect(session.htmlOverlay?.fileDrops == taken)
    }

    @Test func aRefusedReviewIsAskedForOnceItsSlotIsFree() async throws {
        let (store, session) = try attached()
        var asked: [UUID] = []
        store.onReviewRoom = { asked.append($0) }
        let review = page(.review(id: UUID(), title: "plan", format: .text(path: "/tmp/plan.txt")))
        #expect(store.openOverlay(session.id, command: "top"))

        #expect(store.presentReplicaPage(review, forSession: session.id) != nil)
        #expect(asked.isEmpty)
        store.closeOverlay(session.id)
        for _ in 0..<100 where asked.isEmpty { await Task.yield() }

        #expect(asked == [session.id])
        #expect(store.presentReplicaPage(review, forSession: session.id) == nil)
        store.closeOverlay(session.id)
        for _ in 0..<20 { await Task.yield() }
        #expect(asked == [session.id])
    }

    @Test func closingAUrlReplicaHereTellsItsOriginOnce() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(.url("https://example.com/")), forSession: session.id) == nil)
        let local = try #require(session.htmlOverlay?.id)

        let seen = releases(of: local) {
            store.closeOverlay(session.id)
            store.closeOverlay(session.id)
        }

        #expect(seen == [[local, Self.origin]])
    }

    enum RowClose: CaseIterable { case hard, undoable, workspace, undoableWorkspace }

    // regression: the page's close reached the origin over a stream still up, which ended the page there too
    @Test(arguments: RowClose.allCases)
    func aLeavingRowStopsItsStreamBeforeItsPageCloses(_ close: RowClose) throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        let workspace = try #require(store.workspace(forSession: session.id)?.id)
        var pageAtStop: [Bool] = []
        store.onRemoteRowVisibility = { row, shown in if !shown { pageAtStop.append(row.htmlOverlay != nil) } }

        switch close {
        case .hard: store.closeSession(session.id)
        case .undoable: store.softCloseSession(session.id)
        case .workspace: store.removeWorkspace(workspace)
        case .undoableWorkspace: store.softRemoveWorkspace(workspace)
        }

        #expect(pageAtStop == [true])
        #expect(session.htmlOverlay == nil)
    }
}
