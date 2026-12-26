import Foundation
import Testing
@testable import agtermCore

@MainActor
final class WindowLibraryRemoteTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-remote-\(UUID().uuidString)")
    private let workspaceID = UUID()

    deinit { try? FileManager.default.removeItem(at: directory) }

    private var windowFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("windows").path)) ?? []
    }

    private final class Binder: RemoteCatalogEffects {
        let bind: (UUID) -> Bool
        let saveView: () -> Void
        init(bind: @escaping (UUID) -> Bool, saveView: @escaping () -> Void) { (self.bind, self.saveView) = (bind, saveView) }
        func attachCommand(host _: String, pane _: CatalogPane, claim _: Bool) -> String { "attach" }
        func catalogRowAdded(_: Session) {}
        func catalogRowRemoved(_: UUID) {}
        func catalogRowEnded(_: UUID) {}
        func catalogPaneNeedsAttach(_: UUID, session _: UUID) {}
        func catalogBound(_ catalogID: UUID) -> Bool { bind(catalogID) }
        func catalogViewStateChanged() { saveView() }
        func catalogStateChanged(_: RemoteCatalogMirror.State) {}
    }

    private func snapshot(_ catalogID: UUID) -> CatalogSnapshot {
        CatalogSnapshot(epoch: "e1", rev: 0, catalogID: catalogID,
                        versions: CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1), workspaces: [])
    }

    private func mirror(_ library: WindowLibrary, window id: UUID, host: String,
                        viewState: RemoteWindowViewState = RemoteWindowViewState()) throws -> (RemoteCatalogMirror, Binder) {
        let binder = Binder(bind: { catalogID in
            if case .duplicate = library.bindCatalog(catalogID, toWindow: id) { return false }
            return true
        }, saveView: { library.saveRemoteViewState(for: id) })
        let store = try #require(library.store(for: id))
        return (RemoteCatalogMirror(host: host, store: store, effects: binder, viewState: viewState), binder)
    }

    private func catalogSession(_ id: UUID = UUID(), ended: Bool = false) -> CatalogSession {
        let pane = CatalogPane(identity: UUID(), daemon: "agterm-\(id.uuidString)",
                               endpoint: ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx"))
        return CatalogSession(fields: CatalogSessionFields(id: id, name: "s", parent: nil, cwd: "/srv", primary: pane.identity, axis: nil,
                                                           shown: false, lifecycle: ended ? .ended : .live),
                              panes: ended ? [] : [pane])
    }

    private func snapshot(_ catalogID: UUID, sessions: [CatalogSession], epoch: String = "e1") -> CatalogSnapshot {
        CatalogSnapshot(epoch: epoch, rev: 0, catalogID: catalogID, versions: CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1),
                        workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: sessions)])
    }

    @Test func closingARemoteWindowEndsItsPanesWaitToReconnect() throws {
        let library = WindowLibrary(directory: directory)
        let remote = library.newRemoteWindow(host: "buildbox")
        let (mirror, binder) = try mirror(library, window: remote.id, host: "buildbox")
        _ = mirror.receive(.snapshot(snapshot(UUID(), sessions: [catalogSession()])))
        let pane = try #require(library.store(for: remote.id)?.workspaces.flatMap(\.sessions).first?.paneIdentity)
        RemoteReconnectBook.shared.wait(pane: pane, session: UUID(), host: "buildbox", cover: true, reclaim: "n1", now: Date())
        defer { RemoteReconnectBook.shared.cancel(pane: pane) }

        withExtendedLifetime(binder) { library.closeWindow(remote.id) }

        #expect(!RemoteReconnectBook.shared.waiting(pane: pane))
    }

    // a dashboard showing only the right pane closed when the server ended the left one
    @Test func aRemoteWindowsDashboardKeepsTheRightPaneWhenTheServerEndsTheLeftOne() throws {
        let library = WindowLibrary(directory: directory)
        let remote = library.newRemoteWindow(host: "buildbox")
        let (mirror, binder) = try mirror(library, window: remote.id, host: "buildbox")
        var entry = catalogSession()
        let left = entry.panes[0].identity
        entry.panes.append(CatalogPane(identity: UUID(), daemon: "agterm-right", endpoint: entry.panes[0].endpoint))
        _ = mirror.receive(.snapshot(snapshot(UUID(), sessions: [entry])))
        let dashboard = DashboardController()
        dashboard.open(members: [DashboardMember(session: entry.id, surface: .split)])
        DashboardControllerRegistry.shared.register(remote.id, controller: dashboard)
        defer { DashboardControllerRegistry.shared.unregister(remote.id) }

        _ = withExtendedLifetime(binder) {
            mirror.receive(.delta(epoch: "e1", rev: 1, change: .paneRemoved(left, session: entry.id)))
        }

        #expect(dashboard.members == [DashboardMember(session: entry.id, surface: .primary)])
    }

    @Test func aRemoteWindowIsNeverSeededAndKeepsItsSourceAcrossARelaunch() throws {
        let library = WindowLibrary(directory: directory)
        let local = try #require(library.activeWindowID)

        let remote = library.newRemoteWindow(host: "buildbox")
        let store = try #require(library.store(for: remote.id))
        let relaunched = WindowLibrary(directory: directory)

        #expect(store.workspaces.isEmpty)
        #expect(library.windows.map(\.id) == [local, remote.id])
        #expect(relaunched.windows.first { $0.id == remote.id }?.source == WindowSource(host: "buildbox"))
        #expect(relaunched.store(for: remote.id)?.workspaces.isEmpty == true)
        #expect(!windowFiles.contains("\(remote.id.uuidString).json"))
    }

    @Test func bindingACatalogRefusesOneAnotherWindowShowsAndNotesAReplacedOne() {
        let library = WindowLibrary(directory: directory)
        let first = library.newRemoteWindow(host: "a")
        let second = library.newRemoteWindow(host: "b")
        let catalog = UUID(), replacement = UUID()

        let bound = library.bindCatalog(catalog, toWindow: first.id)
        let duplicate = library.bindCatalog(catalog, toWindow: second.id)
        let rebound = library.bindCatalog(replacement, toWindow: first.id)

        #expect(bound == .bound)
        #expect(duplicate == .duplicate(first.id))
        #expect(rebound == .rebound(previous: catalog))
        #expect(WindowLibrary(directory: directory).windows.first { $0.id == first.id }?.source?.catalogID == replacement)
    }

    @Test func aClosedRemoteWindowLeavesTheClaimWalkComplete() {
        let library = WindowLibrary(directory: directory)
        let remote = library.newRemoteWindow(host: "buildbox")
        library.closeWindow(remote.id)

        let walk = library.paneClaims()

        #expect(walk.complete)
        #expect(!walk.claims.contains { $0.windowID == remote.id })
    }

    @Test func aClosedLocalWorkspaceReopensInALocalWindowWhileARemoteOneIsFrontmost() throws {
        let library = WindowLibrary(directory: directory)
        let localStore = try #require(library.activeStore)
        let closing = localStore.addWorkspace(name: "closing")
        _ = localStore.addSession(toWorkspace: closing.id, cwd: "/")
        localStore.removeWorkspace(closing.id)
        let remote = library.newRemoteWindow(host: "buildbox")
        let remoteStore = try #require(library.store(for: remote.id))

        let reopened = library.reopenLatestRecentClosed(into: remoteStore)

        #expect(reopened)
        #expect(library.frontmostWindowID == remote.id)
        #expect(localStore.workspaces.contains { $0.id == closing.id })
        #expect(remoteStore.workspaces.isEmpty)
    }

    /// RemoteFixture holds what a remote window's store reaches only weakly, for as long as a test runs.
    private struct RemoteFixture {
        let window: WindowInfo
        let mirror: RemoteCatalogMirror
        let store: AppStore
        let actions: RemoteCatalogActions
    }

    private func remoteWithCatalog(_ library: WindowLibrary, host: String, sessions: [UUID]) throws -> RemoteFixture {
        let window = library.newRemoteWindow(host: host)
        let (catalogMirror, _) = try mirror(library, window: window.id, host: host)
        let store = try #require(library.store(for: window.id))
        let actions = RemoteCatalogActions(mirror: catalogMirror, runner: { _ in (0, "") })
        store.remoteActions = actions
        let workspace = CatalogWorkspace(id: UUID(), name: "w", sessions: sessions.map {
            CatalogSession(fields: CatalogSessionFields(id: $0, name: "s", parent: nil, cwd: "/", primary: UUID(), axis: nil, shown: false,
                                                        lifecycle: .live), panes: [])
        })
        _ = catalogMirror.receive(.snapshot(CatalogSnapshot(epoch: "e1", rev: 0, catalogID: UUID(),
                                                            versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
                                                            workspaces: [workspace])))
        return RemoteFixture(window: window, mirror: catalogMirror, store: store, actions: actions)
    }

    @Test func aCloseTargetReachesAHiddenRowInARemoteCatalogAndKeepsItsWindowScope() throws {
        let library = WindowLibrary(directory: directory)
        let hidden = UUID(), shown = UUID()
        let remote = try remoteWithCatalog(library, host: "a", sessions: [hidden, shown])
        remote.mirror.detach(sessions: [hidden])
        let other = try remoteWithCatalog(library, host: "b", sessions: [])

        let found = library.resolveCloseTarget(String(hidden.uuidString.prefix(8)), window: nil)
        let scoped = library.resolveCloseTarget(hidden.uuidString, window: remote.window.id.uuidString)
        let elsewhere = library.resolveCloseTarget(hidden.uuidString, window: other.window.id.uuidString)
        let missingWindow = library.resolveCloseTarget(hidden.uuidString, window: "no-such-window")

        guard case .remote(let owner, let id) = found, case .remote = scoped else { Issue.record("hidden row not reached"); return }
        #expect(owner === remote.store)
        #expect(id == hidden)
        guard case .refused = elsewhere, case .unresolvedWindow = missingWindow else {
            Issue.record("a close left its window or widened a missing one")
            return
        }
    }

    @Test func aPrefixSharedByAShownLocalRowAndAHiddenRemoteRowIsAmbiguous() throws {
        let library = WindowLibrary(directory: directory)
        let local = library.newWindow()
        let localStore = try #require(library.store(for: local.id))
        let workspace = localStore.addWorkspace(name: "w")
        let row = try #require(localStore.addSession(toWorkspace: workspace.id, cwd: "/"))
        let prefix = String(row.id.uuidString.prefix(4))
        let twin = try #require(UUID(uuidString: prefix + String(UUID().uuidString.dropFirst(4))))
        let remote = try remoteWithCatalog(library, host: "a", sessions: [twin, UUID()])
        remote.mirror.detach(sessions: [twin])

        let shared = library.resolveCloseTarget(prefix, window: nil)
        let localOnly = library.resolveCloseTarget(row.id.uuidString, window: nil)

        guard case .refused = shared, case .local = localOnly else { Issue.record("the two windows' rows were not weighed together"); return }
    }

    @Test func aSourceSavedBeforeOriginWindowsDecodes() throws {
        let source = try JSONDecoder().decode(WindowSource.self, from: Data(#"{"host":"buildbox"}"#.utf8))

        #expect(source == WindowSource(host: "buildbox"))
        #expect(source.originWindow == nil)
    }

    @Test func onlyAUserOpenMarksAWindowsFirstRowsToClaimTheLead() throws {
        let library = WindowLibrary(directory: directory)
        let origin = UUID()
        let remote = library.newRemoteWindow(host: "mac", originWindow: origin, originName: "build")

        let opened = library.takeOpenClaim(remote.id)
        let askedTwice = library.takeOpenClaim(remote.id)
        _ = library.newRemoteWindow(host: "mac", originWindow: origin, originName: "build")
        let raised = library.takeOpenClaim(remote.id)
        library.closeWindow(remote.id)
        _ = library.newRemoteWindow(host: "mac", originWindow: origin, originName: "build")
        let reopened = library.takeOpenClaim(remote.id)
        let relaunched = WindowLibrary(directory: directory)

        #expect(opened)
        #expect(!askedTwice)
        #expect(!raised)
        #expect(reopened)
        #expect(!relaunched.takeOpenClaim(remote.id))
    }

    private func panel(_ path: String) -> SidebarPanel {
        SidebarPanel(overlay: HtmlOverlay(source: .file(path: path, grantRoot: nil)))
    }

    @Test func aPanelChangedBeforeTheCatalogKeepsTheSavedViewAndSurvivesReconnectAndReopen() throws {
        let library = WindowLibrary(directory: directory)
        let remote = library.newRemoteWindow(host: "buildbox")
        let row = UUID()
        let catalogID = UUID()
        let (first, firstBinder) = try mirror(library, window: remote.id, host: "buildbox")
        _ = first.receive(.snapshot(snapshot(catalogID, sessions: [catalogSession(row)])))
        try #require(library.store(for: remote.id)).save()
        #expect(library.remoteViewState(for: remote.id).selectedSessionID == row)
        withExtendedLifetime(firstBinder) { library.closeWindow(remote.id) }

        let offline = try #require(library.loadStore(for: remote.id))
        offline.openSidebarPanel(panel("/p/one.html"))
        offline.openSidebarPanel(panel("/p/two.html"))
        let page = offline.sidebarPanel?.overlay.id
        #expect(offline.setSidebarPanelHeight(420))
        #expect(offline.sidebarPanel?.overlay.id == page)
        let saved = library.remoteViewState(for: remote.id)
        #expect(saved.selectedSessionID == row)
        #expect(saved.sidebarPanel?.page.source == .file(path: "/p/two.html", grantRoot: nil))
        #expect(saved.sidebarPanel?.height == 420)
        library.closeWindow(remote.id)

        let reopened = try #require(library.loadStore(for: remote.id))
        #expect(reopened.sidebarPanel?.overlay.source == .file(path: "/p/two.html", grantRoot: nil))
        let (second, secondBinder) = try mirror(library, window: remote.id, host: "buildbox", viewState: library.remoteViewState(for: remote.id))
        _ = second.receive(.snapshot(snapshot(catalogID, sessions: [catalogSession(row)])))
        reopened.save()
        #expect(reopened.sidebarPanel?.overlay.source == .file(path: "/p/two.html", grantRoot: nil))
        #expect(library.remoteViewState(for: remote.id).sidebarPanel?.page.source == .file(path: "/p/two.html", grantRoot: nil))
        withExtendedLifetime(secondBinder) { library.closeWindow(remote.id) }

        let beforeReconnect = try #require(library.loadStore(for: remote.id))
        let (third, thirdBinder) = try mirror(library, window: remote.id, host: "buildbox", viewState: library.remoteViewState(for: remote.id))
        #expect(beforeReconnect.closeSidebarPanel())
        let closed = library.remoteViewState(for: remote.id)
        #expect(closed.sidebarPanel == nil)
        #expect(closed.selectedSessionID == row)
        _ = third.receive(.snapshot(snapshot(catalogID, sessions: [catalogSession(row)])))
        #expect(beforeReconnect.sidebarPanel == nil)
        beforeReconnect.save()
        withExtendedLifetime(thirdBinder) { library.closeWindow(remote.id) }
        #expect(try #require(library.loadStore(for: remote.id)).sidebarPanel == nil)
        #expect(library.remoteViewState(for: remote.id).sidebarPanel == nil)
    }

    // forgetting the deleted session saved the window before its filter was back, so a crash lost the filter
    @Test func aReopenedWindowKeepsItsSavedFilterWhenADetachedSessionWasDeletedMeanwhile() throws {
        let library = WindowLibrary(directory: directory)
        let remote = library.newRemoteWindow(host: "buildbox")
        let detached = UUID()
        let catalogID = UUID()
        let (first, firstBinder) = try mirror(library, window: remote.id, host: "buildbox")
        _ = first.receive(.snapshot(snapshot(catalogID, sessions: [catalogSession(detached)])))
        first.detach(sessions: [detached])
        let store = try #require(library.store(for: remote.id))
        store.restoreFocus(ids: [workspaceID], enabled: true)
        store.save()
        withExtendedLifetime(firstBinder) { library.closeWindow(remote.id) }
        let saved = library.remoteViewState(for: remote.id)
        try #require(saved.detachedSessions == [detached])

        library.loadStore(for: remote.id)
        let (second, secondBinder) = try mirror(library, window: remote.id, host: "buildbox", viewState: saved)
        _ = withExtendedLifetime(secondBinder) { second.receive(.snapshot(snapshot(catalogID, sessions: []))) }

        let reopened = library.remoteViewState(for: remote.id)
        #expect(reopened.focusedWorkspaces == [workspaceID])
        #expect(reopened.workspaceFilter)
        #expect(reopened.detachedSessions.isEmpty)
    }

    @Test func aMalformedPanelKeepsTheRestOfTheRemoteViewState() throws {
        let row = UUID()
        let json = #"{ "flaggedOrder": ["\#(row.uuidString)"], "sidebarPanel": { "page": 5, "height": 120 } }"#
        let state = try JSONDecoder().decode(RemoteWindowViewState.self, from: Data(json.utf8))
        #expect(state.flaggedOrder == [row])
        #expect(state.sidebarPanel == nil)
    }
}
