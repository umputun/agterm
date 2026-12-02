import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreReplicaPageTests {
    static let remoteLeft = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    static let remoteRight = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    static let origin = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000001")!

    private final class Changes { var ids: [UUID] = [] }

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

        #expect(store.closeOverlay(row.id))

        #expect(store.session(withID: row.id) == nil)
        #expect(store.session(withID: parent.id) != nil)
    }

    @Test(arguments: [false, true])
    func aReplicaKeepsWhetherThePageAcceptsFiles(accepts: Bool) throws {
        let (store, session) = try attached(split: false)
        var offered = page()
        offered.acceptFiles = accepts ? true : nil

        #expect(store.presentReplicaPage(offered, forSession: session.id) == nil)
        #expect(session.htmlOverlay?.acceptFiles == accepts)
    }

    @Test(arguments: [false, true])
    func aReplicaPageRowKeepsWhetherThePageAcceptsFiles(accepts: Bool) throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        var offered = page()
        offered.acceptFiles = accepts ? true : nil

        let row = try store.addReplicaPageRoot(toWorkspace: ws.id, host: "buildbox", name: nil, page: offered, select: false).get()

        #expect(row.htmlOverlay?.acceptFiles == accepts)
    }

    @Test func aMarkdownReplicaKeepsTheOriginsLinkGrantAndNavigationOnlyWithIt() throws {
        let (store, session) = try attached(split: false)
        let grant = MarkdownLinkGrant(path: "/docs/README.md", root: "/docs")
        var linked = page(.markdown(path: "/docs/README.md"))
        linked.markdownLinks = grant

        #expect(store.presentReplicaPage(linked, forSession: session.id) == nil)
        #expect(session.htmlOverlay?.markdownLinks == grant)
        #expect(session.htmlOverlay?.navigation == true)

        #expect(store.closeOverlay(session.id))
        #expect(store.presentReplicaPage(page(.markdown(path: "/docs/README.md")), forSession: session.id) == nil)
        #expect(session.htmlOverlay?.markdownLinks == nil)
        #expect(session.htmlOverlay?.navigation == false)
    }

    @Test func aReplicaPageRootIsATopLevelRowAtTheEndOfItsWorkspace() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: ws.id, cwd: "/tmp"))

        let row = try store.addReplicaPageRoot(toWorkspace: ws.id, host: "buildbox", name: "dash", page: page(), select: true).get()

        #expect(row.parentID == nil && row.content == .page && row.remoteHost == "buildbox")
        #expect(row.displayName == "dash")
        #expect(store.workspace(forSession: row.id)?.id == ws.id)
        #expect(store.workspaces.first { $0.id == ws.id }?.sessions.map(\.id) == [local.id, row.id])
        #expect(store.selectedSessionID == row.id)
        let shown = try #require(row.htmlOverlay)
        #expect(shown.source == .replica(path: "/docs/index.html", content: .html))
        #expect(shown.replicaOf == Self.origin)
        #expect(HtmlPageOutcomes.shared.outcome(for: shown.id)?.outcome == .pending)
    }

    @Test func aReplicaPageRootAndItsCompanionsAreAbsentFromTheSnapshot() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: ws.id, cwd: "/tmp"))
        let root = try store.addReplicaPageRoot(toWorkspace: ws.id, host: "buildbox", name: nil, page: page(), select: false).get()
        let child = try store.addReplicaPageCompanion(to: root.id, page: page(id: UUID()), select: false).get()
        let terminal = try #require(store.addSession(toWorkspace: ws.id, cwd: "/tmp", remoteHost: "buildbox", parentID: root.id))

        let ids = store.snapshot().workspaces.first { $0.id == ws.id }?.sessions.map(\.id)

        #expect(store.companions(of: root.id).map(\.id) == [child.id, terminal.id])
        #expect(ids == [local.id])
        #expect(root.pageSnapshot == nil)
    }

    @Test func aReplicaPageRootIntoAMissingWorkspaceCreatesNothing() throws {
        let store = makeStore()
        let before = store.workspaces.flatMap(\.sessions).count

        let result = store.addReplicaPageRoot(toWorkspace: UUID(), host: "buildbox", name: nil, page: page(), select: true)

        guard case .failure(let refusal) = result else { Issue.record("a row was created"); return }
        #expect(refusal.message == "the workspace here is gone")
        #expect(store.workspaces.flatMap(\.sessions).count == before)
    }

    @Test func aFilePageIsShownSessionWideUnderItsOwnId() throws {
        let (store, session) = try attached()

        #expect(store.presentReplicaPage(page(size: 70), forSession: session.id) == nil)

        let shown = try #require(session.htmlOverlay)
        #expect(session.htmlOverlayActive)
        #expect(shown.source == .replica(path: "/docs/index.html", content: .html))
        #expect(shown.replicaOf == Self.origin)
        #expect(shown.id != Self.origin)
        #expect(shown.javascript && shown.navigation)
        #expect(session.overlaySizePercent == 70)
        #expect(session.overlayBackgroundColor == "#102030")
        #expect(HtmlPageOutcomes.shared.outcome(for: shown.id) == nil)
        #expect(store.replicaPage(Self.origin.uuidString, forSession: session.id)?.page.id == shown.id)
    }

    @Test func aPageWithoutAGrantIsShownAsAReplicaOfItsFile() throws {
        let (store, session) = try attached()

        #expect(store.presentReplicaPage(page(.file(path: "/docs/index.html", grantRoot: nil)), forSession: session.id) == nil)

        #expect(session.htmlOverlay?.source == .replica(path: "/docs/index.html", content: .html))
    }

    @Test(arguments: [
        (PresentationPageSource.image(path: "/shots/a.png", width: 800, height: 600), ReplicaContent.image(width: 800, height: 600)),
        (.markdown(path: "/docs/README.md"), .markdown),
        (.text(path: "/src/main.go", line: 12), .text(line: 12)),
        (.document(path: "/docs/pr.html"), .document),
        (.pdf(path: "/docs/spec.pdf"), .pdf),
    ])
    func aContentPageIsShownAsAReplicaOfItsKind(source: PresentationPageSource, content: ReplicaContent) throws {
        let (store, session) = try attached()

        #expect(store.presentReplicaPage(page(source), forSession: session.id) == nil)

        let shown = try #require(session.htmlOverlay)
        guard case .replica(_, let kind) = shown.source else { Issue.record("not a replica: \(shown.source)"); return }
        #expect(kind == content)
        #expect(shown.replicaOf == Self.origin)
    }

    @Test func theTreeReportsAContentReplicaByItsKind() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(.text(path: "/src/main.go", line: 12)), forSession: session.id) == nil)

        let node = try #require(store.htmlOverlayNodes(session, zoom: nil)?.first)

        #expect(node.text == ControlTextOverlayNode(file: "/src/main.go", language: TextPage.language(forFile: "/src/main.go"), line: 12))
        #expect(node.file == nil)
        #expect(node.replica == true)
    }

    @Test func aUrlPageLoadsItsFullAddressHere() throws {
        let (store, session) = try attached()

        #expect(store.presentReplicaPage(page(.url("https://example.com/a?b=1")), forSession: session.id) == nil)

        #expect(session.htmlOverlay?.source == .url(try #require(URL(string: "https://example.com/a?b=1"))))
        #expect(session.htmlOverlay?.replicaOf == Self.origin)
    }

    @Test func aPagePresentedForTheOriginsSplitTakesTheMappedPane() throws {
        let (store, session) = try attached()

        #expect(store.presentReplicaPage(page(pane: .identity(Self.remoteRight)), forSession: session.id) == nil)

        #expect(session.paneOverlay(.right)?.html?.replicaOf == Self.origin)
        #expect(!session.htmlOverlayActive)
        #expect(store.replicaPage(Self.origin.uuidString, forSession: session.id)?.pane == .right)
    }

    @Test(arguments: [
        (PresentationPageSource.url("not a url"), PresentationPane?.none, "invalid url"),
        (PresentationPageSource.file(path: "/a.html", grantRoot: nil), PresentationPane.identity(UUID()), PaneOverlayError.paneNotVisible),
    ])
    func aPageThatCannotBePlacedIsRefused(source: PresentationPageSource, pane: PresentationPane?, reason: String) throws {
        let (store, session) = try attached()

        #expect(store.presentReplicaPage(page(source, pane: pane), forSession: session.id) == reason)
        #expect(!session.overlayActive)
    }

    @Test func aTakenSlotRefusesThePage() throws {
        let (store, session) = try attached()
        #expect(store.openOverlay(session.id, command: "top"))

        #expect(store.presentReplicaPage(page(), forSession: session.id) == "overlay already open")
        #expect(session.htmlOverlay == nil)
    }

    @Test func followSelectsTheSession() throws {
        let (store, session) = try attached()
        let ws = try #require(store.currentWorkspaceID)
        let other = try #require(store.addSession(toWorkspace: ws, cwd: "/tmp"))
        store.selectSession(other.id)

        #expect(store.presentReplicaPage(page(follow: true), forSession: session.id) == nil)

        #expect(store.selectedSessionID == session.id)
    }

    @Test func closingByOriginIdFreesTheSlot() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(pane: .identity(Self.remoteRight)), forSession: session.id) == nil)

        store.closeReplicaPage(UUID().uuidString, forSession: session.id)
        #expect(session.paneOverlay(.right) != nil)
        store.closeReplicaPage(Self.origin.uuidString, forSession: session.id)

        #expect(session.paneOverlay(.right) == nil)
    }

    @Test func losingTheStreamClosesThePages() throws {
        let (store, session) = try attached()
        store.setRemoteConnection(.connected, forSession: session.id)
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)

        store.setRemoteConnection(.failed("gone"), forSession: session.id)

        #expect(!session.overlayActive)
        #expect(session.htmlOverlay == nil)
    }

    @Test func aSocketSubmitOnAReplicaIsRefusedAndLeavesItOpen() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)

        #expect(store.submitHtmlOverlay(session.id, pane: nil, value: "x") == .replica)

        #expect(session.htmlOverlayActive)
    }

    @Test func hidingTheReplicaLeavesItsNeighbourAlone() throws {
        let (store, session) = try attached()
        #expect(store.openPaneOverlay(session.id, pane: .right, command: "top") == nil)
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }
        let local = try #require(session.htmlOverlay?.id)

        store.setReplicaPageHidden(Self.origin.uuidString, forSession: session.id, hidden: true)

        #expect(session.overlayHidden(nil))
        #expect(!session.overlayHidden(.right))
        #expect(changes.ids == [local])
        #expect(store.replicaPageState(local, appliedSeq: 3)?.hidden == true)
    }

    @Test func aLogReplicaOpensWithItsRequestAndTheSeedBeforeItsFirstReport() throws {
        let (store, session) = try attached()
        var offered = page(.text(path: "/var/log/app.log", line: nil))
        offered.textLog = TextLog(tail: 200, follow: true)
        offered.textSeed = PresentationTextState(following: false, query: "err", revision: 4, wrap: true)

        #expect(store.presentReplicaPage(offered, forSession: session.id) == nil)

        let shown = try #require(session.htmlOverlay)
        #expect(shown.textLog == TextLog(tail: 200, follow: true))
        #expect(shown.logState?.following == false)
        #expect(shown.textSearch?.query == "err")
        #expect(shown.searchRevision == 4)
        #expect(shown.textWrap)
        let state = store.replicaPageState(shown.id, appliedSeq: 0)?.text
        #expect(state == PresentationTextState(following: false, log: TextLogReport(), query: "err", revision: 4, matches: 0,
                                               current: 0, wrap: true))
    }

    @Test func aJSONLinesReplicaOpensExpandedFromItsSeedAndReportsTheToggle() throws {
        let (store, session) = try attached()
        var offered = page(.text(path: "/src/events.jsonl", line: nil))
        offered.textSeed = PresentationTextState(revision: 0, expand: true)

        #expect(store.presentReplicaPage(offered, forSession: session.id) == nil)

        let shown = try #require(session.htmlOverlay)
        #expect(shown.textExpand)
        #expect(store.replicaPageState(shown.id, appliedSeq: 0)?.text?.expand == true)
        #expect(store.setTextExpand(session.id, pane: nil, mode: .off) == .success(false))
        #expect(store.replicaPageState(shown.id, appliedSeq: 0)?.text?.expand == nil)
    }

    @Test func aTextReplicaReportsItsChangesAndOtherReplicasCarryNoTextState() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(.text(path: "/src/a.diff", line: nil)), forSession: session.id) == nil)
        let local = try #require(session.htmlOverlay?.id)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }

        #expect(store.setTextWrap(session.id, pane: nil, mode: .on) == .success(true))
        #expect(store.setTextExpand(session.id, pane: nil, mode: .on) == .failure(.notJSONLines))
        let revision = store.setTextSearch(local, query: "x")
        store.setTextChangesReport(local, changes: TextChanges(count: 3, current: 1))

        #expect(changes.ids == [local, local, local])
        let state = try #require(store.replicaPageState(local, appliedSeq: 0)?.text)
        #expect(state.wrap && state.query == "x" && state.revision == revision)
        #expect(state.expand == nil)
        #expect(state.changes == TextChanges(count: 3, current: 1))
        #expect(store.textChangesPage(session.id, pane: nil).map(\.id) == .success(local))
        #expect(store.closeOverlay(session.id))

        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        #expect(store.replicaPageState(try #require(session.htmlOverlay?.id), appliedSeq: 0)?.text == nil)
    }

    @Test func followOnAReplicaAnswersAsOnALocalPageOfItsKind() throws {
        let (store, session) = try attached()
        var log = page(.text(path: "/var/log/app.log", line: nil))
        log.textLog = TextLog(tail: 50, follow: true)
        #expect(store.presentReplicaPage(log, forSession: session.id) == nil)
        #expect(store.setTextLogFollowing(session.id, pane: nil, mode: .toggle) == .success(false))
        #expect(store.closeOverlay(session.id))

        #expect(store.presentReplicaPage(page(.text(path: "/src/main.go", line: nil)), forSession: session.id) == nil)
        #expect(store.setTextLogFollowing(session.id, pane: nil, mode: .on) == .failure(.notLog))
        #expect(store.closeOverlay(session.id))

        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        #expect(store.setTextLogFollowing(session.id, pane: nil, mode: .on) == .failure(.page(.replica)))
    }

    @Test func aLocalHideOfTheReplicaIsReported() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }

        store.setOverlaysHidden(session.id, pane: nil, hidden: true)

        #expect(changes.ids == [try #require(session.htmlOverlay?.id)])
    }

    @Test func aRevealOfTheHiddenReplicaIsReported() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        store.setOverlaysHidden(session.id, pane: nil, hidden: true)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }

        #expect(store.revealSessionOverlay(session.id))

        #expect(changes.ids == [try #require(session.htmlOverlay?.id)])
    }

    @Test func aLocalPaneOpenerOverTheReplicaLeavesItsReportedStateAlone() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        let local = try #require(session.htmlOverlay?.id)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }

        #expect(store.openPaneOverlay(session.id, pane: .right, command: "top") == nil)

        #expect(!session.htmlOverlayVisible)
        #expect(store.replicaPageState(local, appliedSeq: 1)?.hidden == false)
        #expect(changes.ids.isEmpty)
    }

    @Test func anOriginHideOutlivesALocalPaneOpener() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        #expect(store.openPaneOverlay(session.id, pane: .right, command: "top") == nil)

        store.setReplicaPageHidden(Self.origin.uuidString, forSession: session.id, hidden: true)
        #expect(store.closePaneOverlay(session.id, pane: .right))

        #expect(!session.htmlOverlayVisible)
        let local = try #require(session.htmlOverlay?.id)
        #expect(store.replicaPageState(local, appliedSeq: 1)?.hidden == true)
    }

    @Test func theStateMirrorsWhatThePageReported() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(), forSession: session.id) == nil)
        let local = try #require(session.htmlOverlay?.id)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }

        store.setHtmlLoadState(local, state: .loaded, error: nil)
        store.setHtmlPage(local, HtmlPageInfo(page: "/docs/next.html", title: "Next", canGoBack: true, canGoForward: false))

        #expect(changes.ids == [local, local])
        let state = try #require(store.replicaPageState(local, appliedSeq: 5))
        #expect(state == PresentationPageState(page: Self.origin.uuidString, title: "Next", address: "/docs/next.html",
                                               load: .loaded, error: nil, canGoBack: true, canGoForward: false,
                                               hidden: false, appliedSeq: 5))
    }

    @Test func aLocalPageReportsNoReplicaChange() throws {
        let (store, session) = try attached()
        let local = HtmlOverlay(source: .file(path: "/a.html", grantRoot: nil))
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: local, sizePercent: nil) == nil)
        let changes = Changes()
        store.onReplicaPageChanged = { changes.ids.append($0) }

        store.setHtmlLoadState(local.id, state: .loaded, error: nil)

        #expect(changes.ids.isEmpty)
        #expect(store.replicaPageState(local.id, appliedSeq: 0) == nil)
    }

    private final class Releases { var pairs: [[UUID]] = [] }

    private func releases(of local: UUID, during action: () -> Void) -> [[UUID]] {
        let seen = Releases()
        HtmlOverlayReleases.shared.onReplicaRelease = { if $0 == local { seen.pairs.append([$0, $1]) } }
        defer { HtmlOverlayReleases.shared.onReplicaRelease = nil }
        action()
        return seen.pairs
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

    @Test func removingTheSessionTellsTheOriginOfAPanePage() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(.url("https://example.com/"), pane: .identity(Self.remoteRight)),
                                         forSession: session.id) == nil)
        let local = try #require(session.paneOverlay(.right)?.html?.id)

        let seen = releases(of: local) { store.closeSession(session.id) }

        #expect(seen == [[local, Self.origin]])
    }

    @Test func aLocalPageIsNoReplicaRelease() throws {
        let (store, session) = try attached()
        let local = HtmlOverlay(source: .file(path: "/a.html", grantRoot: nil))
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: local, sizePercent: nil) == nil)

        #expect(releases(of: local.id) { store.closeOverlay(session.id) }.isEmpty)
    }

    @Test func resizeReachesOnlyTheSessionWideSlot() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(size: 50), forSession: session.id) == nil)

        store.resizeReplicaPage(Self.origin.uuidString, forSession: session.id, sizePercent: 80)

        #expect(session.overlaySizePercent == 80)
    }

    @Test func aHandedOverPageTakesTheOriginsPointSizesAndItsResizes() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(size: 60, points: OverlayPointSize(height: 240)), forSession: session.id) == nil)
        #expect(session.overlayPoints == OverlayPointSize(height: 240))

        store.resizeReplicaPage(Self.origin.uuidString, forSession: session.id, sizePercent: 60,
                                points: OverlayPointSize(width: 900, height: 300))

        #expect(session.overlaySizePercent == 60)
        #expect(session.overlayPoints == OverlayPointSize(width: 900, height: 300))
    }

    @Test func aPictureSizedHereKeepsItsFloatingSizeUnderAReplayedPointOverride() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(size: ImagePage.basePercent, points: OverlayPointSize(width: 640, height: 480)),
                                         forSession: session.id) == nil)

        store.resizeReplicaPage(Self.origin.uuidString, forSession: session.id, sizePercent: ImagePage.basePercent,
                                points: OverlayPointSize(width: 300), merge: true)

        #expect(session.overlaySizePercent == ImagePage.basePercent)
        #expect(session.overlayPoints == OverlayPointSize(width: 300, height: 480))
    }

    @Test func aMergingResizeKeepsTheAxisItDoesNotNameAndAPlainOneReplacesIt() throws {
        let (store, session) = try attached()
        #expect(store.presentReplicaPage(page(size: 95, points: OverlayPointSize(width: 400, height: 300)), forSession: session.id) == nil)

        store.resizeReplicaPage(Self.origin.uuidString, forSession: session.id, sizePercent: 95,
                                points: OverlayPointSize(width: 600), merge: true)
        #expect(session.overlayPoints == OverlayPointSize(width: 600, height: 300))

        store.resizeReplicaPage(Self.origin.uuidString, forSession: session.id, sizePercent: 95,
                                points: OverlayPointSize(width: 500))
        #expect(session.overlayPoints == OverlayPointSize(width: 500))
    }
}
