import Foundation
import Testing
@testable import agtermCore

@MainActor
final class RemoteCatalogMirrorTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-mirror-\(UUID().uuidString)")
    private let store: AppStore
    private let effects = Effects()
    private var mirror: RemoteCatalogMirror
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")
    private static let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)
    private let catalogID = UUID()
    private let workspaceID = UUID()
    private let finalized = Finalized()

    private let events = Events()

    final class Finalized: @unchecked Sendable {
        var ids: [UUID] = []
    }

    final class Events: @unchecked Sendable {
        var drafts: [ControlEventDraft] = []
    }

    init() {
        let finalized = finalized
        let events = events
        store = AppStore(persistence: PersistenceStore(directory: directory), controlEventSink: { events.drafts.append($0) },
                         paneFinalizer: { finalized.ids += $0 })
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState())
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private final class Effects: RemoteCatalogEffects {
        var added: [UUID] = []
        var removed: [UUID] = []
        var ended: [UUID] = []
        var needsAttach: [UUID] = []
        var states: [RemoteCatalogMirror.State] = []
        var collapsedWorkspaces: [UUID] = []
        var bindOK = true
        var viewSaves = 0
        var onViewSave: (() -> Void)?

        var claimed: [UUID] = []
        var reclaims: [UUID: String] = [:]
        func catalogViewStateChanged() {
            viewSaves += 1
            onViewSave?()
        }
        func attachCommand(host: String, pane: CatalogPane, claim: Bool) -> String {
            reclaims[pane.identity] = ZmxLeadBook.shared.pendingReclaim(pane: pane.identity)
            return "attach \(host) \(pane.daemon)\(claim ? " claim" : "")"
        }
        func catalogClaimLead(_ identity: UUID, session _: UUID) { claimed.append(identity) }
        func catalogRowAdded(_ session: Session) { added.append(session.id) }
        func catalogRowRemoved(_ sessionID: UUID) { removed.append(sessionID) }
        func catalogRowEnded(_ sessionID: UUID) { ended.append(sessionID) }
        func catalogPaneNeedsAttach(_ identity: UUID, session _: UUID) { needsAttach.append(identity) }
        func catalogBound(_: UUID) -> Bool { bindOK }
        func catalogStateChanged(_ state: RemoteCatalogMirror.State) { states.append(state) }
        func catalogWorkspaceCollapsed(_ id: UUID) { collapsedWorkspaces.append(id) }
    }

    private final class Surface: TerminalSurface {
        var isRealized = true
        var paneToken = UUID().uuidString
        var tornDown = false
        func teardown() { tornDown = true }
        func promoteToPrimaryPane() {}
    }

    private func pane(_ id: UUID = UUID()) -> CatalogPane {
        CatalogPane(identity: id, daemon: "agterm-\(id.uuidString)", endpoint: Self.endpoint)
    }

    private func session(_ id: UUID = UUID(), name: String = "s", panes: [CatalogPane], shown: Bool = true,
                         ended: Bool = false) -> CatalogSession {
        CatalogSession(fields: CatalogSessionFields(id: id, name: name, parent: nil, cwd: "/srv", primary: panes.first?.identity ?? UUID(),
                                                    axis: panes.count > 1 ? "vertical" : nil, shown: panes.count > 1 && shown,
                                                    lifecycle: ended ? .ended : .live),
                       panes: panes)
    }

    private func snapshot(_ sessions: [CatalogSession], epoch: String = "e1", rev: Int = 0) -> CatalogSnapshot {
        CatalogSnapshot(epoch: epoch, rev: rev, catalogID: catalogID, versions: Self.versions,
                        workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: sessions)])
    }

    private func open(_ sessions: [CatalogSession]) -> CatalogSnapshot {
        let first = snapshot(sessions)
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(first))
        return first
    }

    private func delta(_ rev: Int, _ change: CatalogChange, epoch: String = "e1") {
        _ = mirror.receive(.delta(epoch: epoch, rev: rev, change: change))
    }

    @Test func theMirrorAdoptsTheOriginsMarkedRootStoredLast() throws {
        let rootID = UUID()
        let top = session(panes: [pane()])
        var marked = snapshot([session(panes: [pane()])])
        marked.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: [top]))
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(marked))

        #expect(store.workspaces.map(\.isRoot) == [false, true])
        #expect(store.rootWorkspace?.id == rootID)
        #expect(store.rootWorkspace?.sessions.map(\.id) == [top.fields.id])
    }

    @Test func theMirrorSelectsTheFirstRowInDisplayOrder() throws {
        let rootID = UUID()
        let top = session(panes: [pane()])
        var marked = snapshot([session(panes: [pane()])])
        marked.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: [top]))
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(marked))

        #expect(store.selectedSessionID == top.fields.id)
    }

    @Test(arguments: [false, true])
    func aCatalogMoveOfTheSelectedRowOutOfTheFocusSetRevealsIt(destinationMarked: Bool) throws {
        let rootID = UUID()
        let top = session(panes: [pane()]), other = session(panes: [pane()])
        var before = snapshot([other])
        before.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: [top]))
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(before))
        store.selectSession(top.fields.id)
        store.restoreFocus(ids: destinationMarked ? [rootID, workspaceID] : [rootID], enabled: true)
        var after = snapshot([other, top], rev: 1)
        after.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: []))

        _ = mirror.receive(.snapshot(after))

        #expect(store.workspace(forSession: top.fields.id)?.id == workspaceID)
        #expect(store.selectedSessionID == top.fields.id)
        #expect(store.focusEnabled == destinationMarked)
        #expect(store.focusedWorkspaceIDs == (destinationMarked ? [rootID, workspaceID] : [rootID]))
        #expect(effects.viewSaves == (destinationMarked ? 0 : 1))
    }

    @Test func theViewStateSavedForAFocusRevealHoldsOnlyWorkspacesTheCatalogKept() throws {
        let rootID = UUID(), goneID = UUID()
        let top = session(panes: [pane()]), other = session(panes: [pane()])
        var before = snapshot([other])
        before.workspaces.append(CatalogWorkspace(id: goneID, name: "gone", sessions: []))
        before.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: [top]))
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(before))
        store.selectSession(top.fields.id)
        store.restoreFocus(ids: [rootID, goneID], enabled: true)
        var saved: RemoteWindowViewState?
        effects.onViewSave = { [store] in saved = RemoteWindowViewState.capture(from: store) }
        var after = snapshot([other, top], rev: 1)
        after.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: []))

        _ = mirror.receive(.snapshot(after))

        let state = try #require(saved)
        #expect(state.focusedWorkspaces == [rootID])
        #expect(!state.workspaceFilter)
    }

    @Test func aCatalogReorderInsideTheSelectedRowsWorkspaceKeepsTheFilter() throws {
        let rootID = UUID()
        let first = session(panes: [pane()]), second = session(panes: [pane()])
        var before = snapshot([first, second])
        before.workspaces.append(CatalogWorkspace(id: rootID, name: "", root: true, sessions: [session(panes: [pane()])]))
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(before))
        store.selectSession(second.fields.id)
        store.restoreFocus(ids: [rootID], enabled: true)
        var after = snapshot([second, first], rev: 1)
        after.workspaces.append(before.workspaces[1])

        _ = mirror.receive(.snapshot(after))

        #expect(store.workspaces[0].sessions.map(\.id) == [second.fields.id, first.fields.id])
        #expect(store.selectedSessionID == second.fields.id)
        #expect(store.focusEnabled)
        #expect(effects.viewSaves == 0)
    }

    @Test func anOlderPeersCatalogLeavesTheMirrorWithoutARoot() {
        open([session(panes: [pane()])])

        #expect(store.rootWorkspace == nil)
    }

    @Test func theSnapshotBuildsEveryRowWithItsCatalogIdentitiesAndAttaches() throws {
        let left = pane(), right = pane()
        let split = session(name: "build", panes: [left, right])
        let single = session(panes: [pane()])

        _ = open([split, single])

        let row = try #require(store.session(withID: split.id))
        #expect(store.workspaces.map(\.id) == [workspaceID])
        #expect(store.workspaces[0].sessions.map(\.id) == [split.id, single.id])
        #expect(row.paneIdentity == left.identity)
        #expect(row.splitPaneIdentity == right.identity)
        #expect(row.hasSplit && row.isSplit)
        #expect(row.initialCommand == "attach box \(left.daemon)")
        #expect(row.splitInitialCommand == "attach box \(right.daemon)")
        #expect(row.commandWait && row.splitCommandWait)
        #expect(row.remoteHost == "box")
        #expect(row.customName == "build")
        #expect(row.remotePresentation?.binding.catalogOwned == true)
        #expect(row.remotePresentation?.binding.originHeadless == true)
        #expect(effects.added == [split.id, single.id])
        #expect(mirror.state == .connected)
    }

    @Test func aCatalogRowReportsItsServerSessionIDFromCreation() throws {
        let entry = session(panes: [pane()])
        _ = open([entry])

        let node = try #require(store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == entry.id.uuidString })
        #expect(node.remoteHost == "box")
        #expect(node.remoteSessionID == entry.id.uuidString)
        delta(1, .sessionRemoved(entry.id))

        let edges = events.drafts.filter { $0.kind == .remoteOpened || $0.kind == .remoteClosed }
        #expect(edges.map(\.kind) == [.remoteOpened, .remoteClosed])
        #expect(edges.allSatisfy { $0.session == entry.id.uuidString && $0.payload.remoteSessionID == entry.id.uuidString })
    }

    @Test func aRemovedSessionLosesItsRowAndAnAddedOneGainsOne() {
        let first = session(panes: [pane()])
        let second = session(panes: [pane()])
        _ = open([first])

        delta(1, .sessionAdded(second, workspace: workspaceID, index: 0))
        delta(2, .sessionRemoved(first.id))

        #expect(store.workspaces[0].sessions.map(\.id) == [second.id])
        #expect(effects.removed == [first.id])
    }

    @Test func aRenameAndAReorderMoveTheRowsInPlace() throws {
        let first = session(name: "a", panes: [pane()])
        let second = session(name: "b", panes: [pane()])
        _ = open([first, second])
        let row = try #require(store.session(withID: first.id))
        var renamed = first.fields
        renamed.name = "renamed"

        delta(1, .sessionChanged(renamed))
        delta(2, .sessionOrder([second.id, first.id], workspace: workspaceID))

        #expect(store.workspaces[0].sessions.map(\.id) == [second.id, first.id])
        #expect(store.session(withID: first.id) === row)
        #expect(row.customName == "renamed")
    }

    private func pageRow(_ id: UUID = UUID(), name: String = "docs") -> CatalogSession {
        let page = CatalogPage(kind: "url", identity: "https://example.com", endpoint: Self.endpoint)
        return CatalogSession(fields: CatalogSessionFields(id: id, name: name, parent: nil, cwd: "/srv", primary: id, axis: nil,
                                                           shown: false, lifecycle: .live, page: page),
                              panes: [])
    }

    @Test func aPageRowIsAPageBoundToItsServerWithNoPane() throws {
        let page = pageRow()

        _ = open([page])

        let row = try #require(store.session(withID: page.id))
        #expect(row.content == .page)
        #expect(row.initialCommand == nil)
        #expect(row.remotePresentation?.binding.catalogOwned == true)
        #expect(row.remotePresentation?.binding.origin?.endpoint == Self.endpoint)
        #expect(effects.added == [page.id])
    }

    @Test func anUnnamedRowFollowsItsTitleAndANamedOneKeepsItsName() throws {
        var unnamed = session(name: "srv", panes: [pane()])
        unnamed.fields.customName = ""
        var named = session(name: "build", panes: [pane()])
        named.fields.customName = "build"
        _ = open([unnamed, named])
        let unnamedRow = try #require(store.session(withID: unnamed.id))
        let namedRow = try #require(store.session(withID: named.id))

        unnamedRow.oscTitle = "omp"
        namedRow.oscTitle = "omp"

        #expect(unnamedRow.customName == nil)
        #expect(unnamedRow.displayName == "omp")
        #expect(namedRow.displayName == "build")
    }

    @Test func aRowFromAServerWithoutCustomNameKeepsTheCatalogNameOverItsTitle() throws {
        let legacy = session(name: "srv", panes: [pane()])
        _ = open([legacy])
        let row = try #require(store.session(withID: legacy.id))

        row.oscTitle = "omp"

        #expect(row.displayName == "srv")
    }

    @Test func aPageRowKeepsItsCatalogLabelBesideAnEmptyCustomName() throws {
        var page = pageRow()
        page.fields.customName = ""

        _ = open([page])

        #expect(try #require(store.session(withID: page.id)).customName == "docs")
    }

    @Test func aPageRowKeepsItsShownPageThroughARenameAndAReorderAndLeavesWithItsRemoval() throws {
        let page = pageRow()
        let other = session(panes: [pane()])
        _ = open([page, other])
        let row = try #require(store.session(withID: page.id))
        store.showCatalogPageRefusal("waiting for box", inRow: page.id)
        let shown = try #require(row.htmlOverlay?.id)
        var renamed = page.fields
        renamed.name = "manual"

        delta(1, .sessionChanged(renamed))
        delta(2, .sessionOrder([other.id, page.id], workspace: workspaceID))

        #expect(store.session(withID: page.id) === row)
        #expect(row.customName == "manual")
        #expect(row.htmlOverlay?.id == shown)
        delta(3, .sessionRemoved(page.id))
        #expect(store.session(withID: page.id) == nil)
        #expect(effects.removed == [page.id])
    }

    @Test func aPageRowTakesTheEndpointACatalogChangeMovesItTo() throws {
        let page = pageRow()
        _ = open([page])
        let row = try #require(store.session(withID: page.id))
        store.showCatalogPageRefusal("waiting for box", inRow: page.id)
        let shown = try #require(row.htmlOverlay?.id)
        let moved = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/run/zmx-2")
        var changed = page.fields
        changed.page = CatalogPage(kind: "url", identity: "https://example.com", endpoint: moved)

        delta(1, .sessionChanged(changed))

        #expect(store.session(withID: page.id) === row)
        #expect(row.remotePresentation?.binding.origin?.endpoint == moved)
        #expect(row.htmlOverlay?.id == shown)
    }

    @Test func aPageReplacingAProgramInItsRowDropsTheProgramAndItsProgress() throws {
        let page = pageRow()
        _ = open([page])
        let row = try #require(store.session(withID: page.id))
        #expect(store.openOverlay(page.id, command: "build"))
        let program = SpySurface()
        row.overlaySurface = program
        store.reportProgress(.update(PaneProgress(state: .set, percent: 10)), token: program.progressToken, session: row)

        store.showCatalogPageRefusal("waiting for box", inRow: page.id)

        let cleared = try #require(events.drafts.last { $0.kind == .progress }?.payload)
        #expect(cleared.reason == "replaced")
        #expect(cleared.pane == "overlay")
        #expect(row.overlaySurface == nil)
        #expect(program.teardownCount == 1)
    }

    @Test func aPageRowsFailedPageIsReplacedOnlyByAnotherReason() throws {
        let page = pageRow()
        _ = open([page])
        let row = try #require(store.session(withID: page.id))

        store.showCatalogPageRefusal("waiting for box", inRow: page.id)
        let waiting = try #require(row.htmlOverlay?.id)
        store.showCatalogPageRefusal("waiting for box", inRow: page.id)
        let repeated = row.htmlOverlay?.id
        store.showCatalogPageRefusal("no such page", inRow: page.id)

        #expect(repeated == waiting)
        #expect(row.htmlOverlay?.id != waiting)
        #expect(row.htmlOverlay?.source == .unreadable(reason: "no such page"))
        #expect(row.htmlOverlay?.loadState == .failed)
        #expect(row.htmlOverlay?.loadError == "no such page")
    }

    @Test func aFailedPageIsShownOnlyOnAServerPageRow() throws {
        let terminal = session(panes: [pane()])
        _ = open([terminal])

        store.showCatalogPageRefusal("x", inRow: terminal.id)

        #expect(store.session(withID: terminal.id)?.overlayActive == false)
    }

    @Test func aLostDaemonKeepsTheRowAndItsScreenAndMarksItEnded() throws {
        let only = pane()
        let entry = session(panes: [only])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.surface = surface
        var ended = entry.fields
        ended.lifecycle = .ended

        delta(1, .paneRemoved(only.identity, session: entry.id))
        let afterRemoval = (row.ended, store.session(withID: entry.id) != nil)
        delta(2, .sessionChanged(ended))

        #expect(afterRemoval == (false, true))
        #expect(store.session(withID: entry.id) === row)
        #expect(row.ended)
        #expect(row.surface === surface)
        #expect(!surface.tornDown)
        #expect(effects.removed.isEmpty)
    }

    @Test func anEndedSessionThisMacNeverShowedGetsTheEndedLineInsteadOfAShell() throws {
        let entry = session(panes: [], ended: true)

        _ = open([entry])

        let row = try #require(store.session(withID: entry.id))
        #expect(row.ended)
        #expect(row.initialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(row.initialCommand?.contains("Ended on") == true)
        #expect(row.commandWait)
        #expect(effects.added.isEmpty)
        #expect(row.remoteRowNotice == "Ended on box")
    }

    @Test func aSplitRowEndingBeforeEitherAttachStartedRunsTheEndedLineInBothPanes() throws {
        let entry = session(panes: [pane(), pane()])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        var ended = entry.fields
        ended.lifecycle = .ended

        delta(1, .sessionChanged(ended))

        #expect(row.ended)
        #expect(row.initialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(row.splitInitialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(effects.ended == [entry.id])
    }

    @Test func anEndingRowWithdrawsWhatItsStreamShowedAndKeepsItsTerminal() throws {
        let entry = session(panes: [pane()])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.surface = surface
        store.applyRemoteInfo(PresentationInfo(source: "3 agents", markdown: false, hideAfter: 0), forSession: entry.id)
        store.applyRemoteContext("deploying", forSession: entry.id)
        var ended = entry.fields
        ended.lifecycle = .ended

        delta(1, .sessionChanged(ended))

        #expect(row.effectiveInfo == nil)
        #expect(row.effectiveContext == nil)
        #expect(row.surface === surface)
        #expect(!surface.tornDown)
    }

    @Test func anEndingRowKeepsTheCommandsOfPanesAlreadyRunning() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        row.surface = Surface()
        var ended = entry.fields
        ended.lifecycle = .ended

        delta(1, .sessionChanged(ended))

        #expect(row.initialCommand == "attach box \(left.daemon)")
        #expect(row.splitInitialCommand == RemoteSession.endedCommand(host: "box"))
    }

    @Test func aPaneTheCatalogDropsGivesItsChannelBack() async {
        let pool = SshConnectionPool(host: "box", root: "/tmp/agterm-ssh-501", key: "w") { _ in 0 }
        let pooled = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(),
                                         pool: pool)
        let kept = session(panes: [pane()])
        let dropped = session(panes: [pane()])
        for entry in [kept, dropped] { pool.lease("pane:\(entry.panes[0].identity)") }
        _ = pooled.receive(.snapshot(snapshot([kept, dropped])))

        _ = pooled.receive(.delta(epoch: "e1", rev: 1, change: .sessionRemoved(dropped.id)))

        #expect(pool.load == [1])
        #expect(pool.lease("pane:\(kept.panes[0].identity)") == pool.lease("pane:\(UUID())"))
    }

    @Test func theStoreCarriesTheConnectionTheWindowShows() {
        let initial = store.catalogState

        _ = open([])
        let connected = store.catalogState
        mirror.connectionLost("exit 255")

        #expect(initial == .connecting)
        #expect(connected == .connected)
        #expect(store.catalogState == .disconnected("exit 255"))
    }

    @Test func aKilledPrimaryPromotesASplitWhoseAttachHasNotStarted() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let primary = Surface()
        row.surface = primary
        var promoted = entry.fields
        promoted.primary = right.identity
        promoted.axis = nil
        promoted.shown = false

        delta(1, .paneRemoved(left.identity, session: entry.id))
        delta(2, .sessionChanged(promoted))

        #expect(store.session(withID: entry.id) === row)
        #expect(row.paneIdentity == right.identity)
        #expect(!row.hasSplit)
        #expect(row.initialCommand == "attach box \(right.daemon)")
        #expect(primary.tornDown)
        #expect(effects.needsAttach == [right.identity])
    }

    @Test func aSwapTheServerMadeSwapsTheSlotsEvenWhileAnAttachIsStarting() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        var swapped = entry.fields
        swapped.primary = right.identity

        delta(1, .sessionChanged(swapped))

        #expect(row.paneIdentity == right.identity)
        #expect(row.splitPaneIdentity == left.identity)
        #expect(row.initialCommand == "attach box \(right.daemon)")
        #expect(row.splitInitialCommand == "attach box \(left.daemon)")
    }

    @Test func aSplitAddedAndClosedOnTheServerOpensAndClosesHere() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        var withSplit = entry.fields
        withSplit.axis = "horizontal"
        withSplit.shown = true

        delta(1, .paneAdded(right, session: entry.id))
        delta(2, .sessionChanged(withSplit))
        let opened = (row.hasSplit, row.isSplit, row.splitPaneIdentity, row.splitAxis)
        delta(3, .paneRemoved(right.identity, session: entry.id))
        delta(4, .sessionChanged(entry.fields))

        #expect(opened == (true, true, right.identity, .topBottom))
        #expect(!row.hasSplit)
        #expect(row.splitPaneIdentity == nil)
        #expect(row.paneIdentity == left.identity)
    }

    @Test func aSessionMovedOutOfARemovedWorkspaceKeepsItsRow() throws {
        let entry = session(panes: [pane()])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let other = UUID()
        let next = CatalogSnapshot(epoch: "e1", rev: 1, catalogID: catalogID, versions: Self.versions,
                                   workspaces: [CatalogWorkspace(id: other, name: "ops", sessions: [entry])])

        _ = mirror.receive(.snapshot(next))

        #expect(store.workspaces.map(\.id) == [other])
        #expect(store.session(withID: entry.id) === row)
        #expect(effects.removed.isEmpty)
    }

    @Test func aSessionTheServerMovesIntoANewWorkspaceKeepsItsRowThroughEveryFrame() throws {
        let entry = session(panes: [pane()])
        let current = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.surface = surface
        let target = UUID()
        let next = CatalogSnapshot(epoch: "e1", rev: 0, catalogID: catalogID, versions: Self.versions,
                                   workspaces: [CatalogWorkspace(id: target, name: "ops", sessions: [entry])])

        let changes = current.changes(to: next)
        for (offset, change) in changes.enumerated() { delta(offset + 1, change) }

        #expect(changes.map(\.kind) == ["workspace.added", "session.moved", "workspace.removed"])
        #expect(store.workspaces.map(\.id) == [target])
        #expect(store.session(withID: entry.id) === row)
        #expect(row.surface === surface)
        #expect(!surface.tornDown)
        #expect(effects.removed.isEmpty)
    }

    @Test func aCompanionMadeTopLevelInPlaceReportsTheTreeChange() throws {
        let parent = session(panes: [pane()])
        var companion = session(panes: [pane()])
        companion.fields.parent = parent.id
        let before = open([parent, companion])
        let row = try #require(store.session(withID: companion.id))
        companion.fields.parent = nil
        let seen = events.drafts.count

        for (rev, change) in before.changes(to: snapshot([parent, companion])).enumerated() { delta(rev + 1, change) }

        #expect(row.parentID == nil)
        #expect(store.workspaces.first?.sessions.map(\.id) == [parent.id, companion.id])
        #expect(events.drafts.dropFirst(seen).contains { $0.kind == .treeChanged })
    }

    @Test func aCompanionMovedUnderAnotherParentKeepsItsRowAndTakesTheNewGroupAndOrder() throws {
        let first = session(panes: [pane()])
        let second = session(panes: [pane()])
        var companion = session(panes: [pane()])
        companion.fields.parent = first.id
        let before = open([first, companion, second])
        let row = try #require(store.session(withID: companion.id))
        companion.fields.parent = second.id

        for (rev, change) in before.changes(to: snapshot([first, second, companion])).enumerated() { delta(rev + 1, change) }

        #expect(store.session(withID: companion.id) === row)
        #expect(row.parentID == second.id)
        #expect(store.workspaces.first?.sessions.map(\.id) == [first.id, second.id, companion.id])
        #expect(effects.removed.isEmpty)
    }

    @Test func removingAParentLeavesItsCompanionUntilItsOwnRemoval() throws {
        let parent = session(panes: [pane()])
        var companion = session(panes: [pane()])
        companion.fields.parent = parent.id
        _ = open([parent, companion])
        let child = try #require(store.session(withID: companion.id))
        let surface = Surface()
        child.surface = surface

        delta(1, .sessionRemoved(parent.id))
        let afterParent = (store.session(withID: companion.id) === child, surface.tornDown, effects.removed)
        delta(2, .sessionRemoved(companion.id))

        #expect(afterParent.0)
        #expect(!afterParent.1)
        #expect(afterParent.2 == [parent.id])
        #expect(effects.removed == [parent.id, companion.id])
        #expect(surface.tornDown)
    }

    @Test func anEndpointChangeReattachesARunningPaneAndRetargetsOneNotStarted() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        row.surface = Surface()
        let moved = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/run/new")

        delta(1, .paneChanged(CatalogPane(identity: left.identity, daemon: left.daemon, endpoint: moved), session: entry.id))
        delta(2, .paneChanged(CatalogPane(identity: right.identity, daemon: "agterm-renamed", endpoint: moved), session: entry.id))

        #expect(effects.needsAttach.contains(left.identity))
        #expect(!effects.needsAttach.contains(right.identity))
        #expect(row.splitInitialCommand == "attach box agterm-renamed")
        #expect(row.remotePresentation?.binding.origin?.endpoint == moved)
    }

    @Test func aFreshWindowSelectsItsFirstRow() {
        let first = session(panes: [pane()])
        _ = open([first, session(panes: [pane()])])

        #expect(store.selectedSessionID == first.id)
    }

    @Test func anEmptyCatalogSelectsItsFirstRowWhenOneArrivesAndKeepsIt() {
        let first = session(panes: [pane()])
        let second = session(panes: [pane()])
        _ = open([])

        delta(1, .sessionAdded(first, workspace: workspaceID, index: 0))
        let afterFirst = store.selectedSessionID
        delta(2, .sessionAdded(second, workspace: workspaceID, index: 0))

        #expect(afterFirst == first.id)
        #expect(store.selectedSessionID == first.id)
    }

    @Test func aSavedSelectionTheServerRemovedFallsBackToTheFirstRow() {
        let only = session(panes: [pane()])
        let viewed = RemoteCatalogMirror(host: "box", store: store, effects: effects,
                                         viewState: RemoteWindowViewState(selectedSessionID: UUID()))

        _ = viewed.receive(.snapshot(snapshot([only])))

        #expect(store.selectedSessionID == only.id)
    }

    @Test func aGapOrAnotherEpochAsksForASnapshotAndAppliesNothing() {
        let entry = session(panes: [pane()])
        _ = open([entry])

        delta(2, .sessionRemoved(entry.id))
        let afterGap = mirror.needsSnapshot
        mirror.subscribing()
        _ = mirror.receive(.snapshot(snapshot([entry])))
        delta(1, .sessionRemoved(entry.id), epoch: "e2")

        #expect(afterGap)
        #expect(mirror.needsSnapshot)
        #expect(store.session(withID: entry.id) != nil)
    }

    @Test func anUnknownChangeAdvancesTheCursorSoTheNextOneApplies() {
        let entry = session(panes: [pane()])
        _ = open([entry])

        _ = mirror.receive(.unknown(kind: "session.teleported", epoch: "e1", rev: 1))
        delta(2, .sessionRemoved(entry.id))

        #expect(!mirror.needsSnapshot)
        #expect(store.session(withID: entry.id) == nil)
    }

    @Test func aChunkedSnapshotAppliesOnlyAtItsCommit() throws {
        let entry = session(panes: [pane()])
        let data = try JSONEncoder().encode(snapshot([entry]))
        let half = data.count / 2

        _ = mirror.receive(.chunk(index: 0, data: data[..<half].base64EncodedString()))
        _ = mirror.receive(.chunk(index: 1, data: data[half...].base64EncodedString()))
        let beforeCommit = store.session(withID: entry.id)
        _ = mirror.receive(.commit(epoch: "e1", rev: 0, chunks: 2))

        #expect(beforeCommit == nil)
        #expect(store.session(withID: entry.id) != nil)
    }

    @Test func aPingIsAnsweredWithAnAck() {
        #expect(mirror.receive(.ping) == .ack)
    }

    @Test func anOriginWithoutACatalogVersionIsRefusedForGood() {
        let refused = mirror.checkVersions(nil, app: AppIdentity(version: "0.49.0"))
        _ = mirror.receive(.snapshot(snapshot([session(panes: [pane()])])))
        mirror.subscribing()

        #expect(!refused)
        #expect(mirror.state == .refused("box runs agterm 0.49.0, which cannot serve a remote window; update agterm there or run agterm-server"))
        #expect(store.workspaces.isEmpty)
    }

    @Test func aMacAdvertisingACatalogIsAcceptedAndMarkedAsAMacOrigin() {
        let accepted = mirror.checkVersions(nil, mac: Self.versions, app: AppIdentity(version: "0.60.0"))

        #expect(accepted)
        #expect(mirror.originIsMac)
        #expect(mirror.state != .refused(""))
    }

    @Test func aServerAdvertisementLeavesTheOriginHeadless() {
        #expect(mirror.checkVersions(Self.versions, app: nil))
        #expect(!mirror.originIsMac)
    }

    @Test func aFinalRefusalStopsTheMirrorAndAPassingOneShowsTheReason() {
        _ = mirror.receive(.refused(reason: "window closed on box", final: false))
        #expect(mirror.state == .disconnected("window closed on box"))

        _ = mirror.receive(.refused(reason: "box is not running Live sessions", final: true))
        #expect(mirror.state == .refused("box is not running Live sessions"))
    }

    @Test func aMacSpeakingANewerCatalogIsRefusedNamingBoth() {
        #expect(RemoteCatalogMirror.versionRefusal(host: "box", versions: nil, mac: CatalogVersions(server: "9", protocolVersion: 1, catalog: 2),
                                                   app: nil) == "box speaks catalog 2, this Mac speaks catalog 1")
    }

    @Test func aNewerCatalogVersionIsRefusedNamingBoth() {
        #expect(RemoteCatalogMirror.versionRefusal(host: "box", versions: CatalogVersions(server: "9", protocolVersion: 1, catalog: 2), app: nil)
            == "box speaks catalog 2, this Mac speaks catalog 1")
        #expect(RemoteCatalogMirror.versionRefusal(host: "box", versions: Self.versions, app: nil) == nil)
    }

    @Test func aCatalogAnotherWindowShowsStopsTheMirror() {
        effects.bindOK = false

        _ = open([session(panes: [pane()])])

        #expect(store.workspaces.isEmpty)
        if case .refused = mirror.state {} else { Issue.record("expected refused, got \(mirror.state)") }
    }

    @Test func aLostConnectionKeepsTheRowsAndShowsDisconnected() {
        let entry = session(panes: [pane()])
        _ = open([entry])

        mirror.connectionLost("ssh exited")

        #expect(mirror.state == .disconnected("ssh exited"))
        #expect(store.session(withID: entry.id) != nil)
    }

    @Test func presentationLayoutNeverMovesACatalogRow() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let layout = PresentationLayout(panes: [right.identity], primary: right.identity, axis: nil, shown: false)

        let closable = store.applyRemoteLayout(layout, forSession: entry.id, attach: RecordingAttachLines())

        #expect(closable.isEmpty)
        #expect(row.paneIdentity == left.identity)
        #expect(row.isSplit)
        #expect(!store.canCloseRemovedRemotePane(left.identity, forSession: entry.id))
    }

    @Test func savedViewStateIsAppliedToTheRowsItNames() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        var view = RemoteWindowViewState(selectedSessionID: entry.id)
        view.sessions[entry.id] = .init(focusedPane: left.identity, fontSize: 15, splitRatio: 0.3)
        let viewed = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: view)

        _ = viewed.receive(.snapshot(snapshot([entry])))

        let row = try #require(store.session(withID: entry.id))
        #expect(row.fontSize == 15)
        #expect(row.splitRatio == 0.3)
        #expect(!row.splitFocused)
        #expect(store.selectedSessionID == entry.id)
    }

    @Test func aRowsViewSurvivesReopenWithEachPaneBackground() throws {
        let split = session(panes: [pane(), pane()]), plain = session(panes: [pane()]), unsplit = session(panes: [pane()])
        _ = open([split, plain, unsplit])
        let row = try #require(store.session(withID: split.id))
        let mark = BackgroundWatermark(kind: .text, text: "PROD")
        let left = BackgroundWatermark(kind: .text, text: "L"), right = BackgroundWatermark(kind: .text, text: "R")
        row.backgroundWatermark = mark
        row.paneBackgrounds = PaneBackgrounds(left: left, right: right, scratch: BackgroundWatermark(kind: .text, text: "S"))
        row.isExpanded = false
        row.context = "deploy"
        try #require(store.session(withID: unsplit.id)).paneBackgrounds = PaneBackgrounds(right: right)
        let saved = try JSONDecoder().decode(RemoteWindowViewState.self,
                                             from: JSONEncoder().encode(RemoteWindowViewState.capture(from: store)))
        let reopened = AppStore(persistence: PersistenceStore(directory: directory.appendingPathComponent("reopened")), paneFinalizer: nil)
        let next = RemoteCatalogMirror(host: "box", store: reopened, effects: effects, viewState: saved)

        _ = next.receive(.snapshot(snapshot([split, plain, unsplit])))

        let back = try #require(reopened.session(withID: split.id))
        #expect(back.backgroundWatermark == mark)
        #expect(back.paneBackgrounds == PaneBackgrounds(left: left, right: right))
        #expect(!back.isExpanded)
        #expect(back.context == "deploy")
        #expect(saved.sessions[plain.id] == nil)
        #expect(reopened.session(withID: plain.id)?.isExpanded == true)
        #expect(reopened.session(withID: unsplit.id)?.paneBackgrounds == PaneBackgrounds())
    }

    @Test func theWindowsFocusFilterAndFlaggedOrderComeBackOnceOnReopen() {
        var first = session(panes: [pane()]), second = session(panes: [pane()])
        first.fields.flagged = true
        second.fields.flagged = true
        let view = RemoteWindowViewState(focusedWorkspaces: [workspaceID, UUID()], workspaceFilter: true, flaggedOrder: [second.fields.id, first.fields.id])
        let viewed = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: view)

        _ = viewed.receive(.snapshot(snapshot([first, second])))
        let restored = (store.focusedWorkspaceIDs, store.focusEnabled, store.flaggedOrder)
        store.restoreFocus(ids: [], enabled: false)
        _ = viewed.receive(.snapshot(snapshot([first, second], rev: 1)))

        #expect(restored.0 == [workspaceID])
        #expect(restored.1)
        #expect(restored.2 == [second.fields.id, first.fields.id])
        #expect(!store.focusEnabled)
    }

    @Test func flagAndTintFollowTheCatalogAndAnOlderServerLeavesThemToThisMac() throws {
        var marked = session(panes: [pane()])
        let older = session(panes: [pane()])
        marked.fields.flagged = true
        marked.fields.tint = "red"
        marked.fields.tintOn = ["name"]
        _ = open([marked, older])
        store.setFlag(true, forSession: older.id)
        let row = try #require(store.session(withID: marked.id))
        let arrived = (row.flagged, row.tint)

        marked.fields.flagged = false
        marked.fields.tint = ""
        marked.fields.tintOn = nil
        delta(1, .sessionChanged(marked.fields))
        delta(2, .sessionChanged(older.fields))
        delta(3, .workspaceChanged(id: workspaceID, name: "w", tint: "#ff8800", tintOn: ["icon"]))
        let workspaceTint = store.workspaces.first?.tint
        delta(4, .workspaceChanged(id: workspaceID, name: "renamed"))

        #expect(arrived.0)
        #expect(arrived.1 == SidebarTint(color: .red, parts: [.name]))
        #expect(!row.flagged)
        #expect(row.tint == nil)
        #expect(store.session(withID: older.id)?.flagged == true)
        #expect(workspaceTint == SidebarTint(color: .hex("#ff8800"), parts: [.icon]))
        #expect(store.workspaces.first?.tint == workspaceTint)
    }

    @Test func theServerKeepsFlagsOnlyWhenItsCatalogNamesAWorkspaceTint() {
        var flagged = session(panes: [pane()])
        flagged.fields.flagged = true
        _ = open([flagged, session(panes: [pane()])])
        let older = mirror.ownsFlags

        delta(1, .workspaceChanged(id: workspaceID, name: "w", tint: ""))

        #expect(!older)
        #expect(mirror.ownsFlags)
        #expect(mirror.flaggedCount == 1)
        #expect(!mirror.allFlagged(inWorkspace: workspaceID))
        #expect(!mirror.allFlagged(inWorkspace: UUID()))
    }

    @Test func aWorkspaceCreatedCollapsedFoldsWhenItsRowArrivesAfterOtherChanges() {
        let existing = session(panes: [pane()])
        _ = open([existing])
        let created = UUID()

        mirror.collapseWhenShown(created)
        delta(1, .sessionChanged(existing.fields))
        delta(2, .workspaceAdded(CatalogWorkspace(id: created, name: "new", sessions: []), index: 1))
        delta(3, .workspaceChanged(id: created, name: "renamed"))

        #expect(store.workspaces.first { $0.id == created }?.isExpanded == false)
        #expect(effects.collapsedWorkspaces.isEmpty)
    }

    @Test func aWorkspaceCreatedCollapsedThatArrivedFirstIsFoldedThroughTheSidebar() {
        _ = open([session(panes: [pane()])])
        let created = UUID()
        delta(1, .workspaceAdded(CatalogWorkspace(id: created, name: "new", sessions: []), index: 1))

        mirror.collapseWhenShown(created)

        #expect(effects.collapsedWorkspaces == [created])
    }

    @Test func aCreatedRowIsSelectedWhenTheCatalogBringsIt() {
        let existing = session(panes: [pane()])
        _ = open([existing])
        store.selectSession(existing.id)
        let created = session(panes: [pane()])

        mirror.selectWhenShown(created.id, from: existing.id)
        let before = store.selectedSessionID
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 1))

        #expect(before == existing.id)
        #expect(store.selectedSessionID == created.id)
    }

    @Test func aCreatedRowThatArrivedFirstIsSelectedWhenTheSelectionStayed() {
        let existing = session(panes: [pane()])
        _ = open([existing])
        store.selectSession(existing.id)
        let created = session(panes: [pane()])
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 1))

        mirror.selectWhenShown(created.id, from: existing.id)

        #expect(store.selectedSessionID == created.id)
    }

    @Test func aCreatedRowThatArrivedFirstIsNotSelectedOnceTheUserMovedOn() {
        let existing = session(panes: [pane()])
        let other = session(panes: [pane()])
        _ = open([existing, other])
        store.selectSession(other.id)
        let created = session(panes: [pane()])
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 2))

        mirror.selectWhenShown(created.id, from: existing.id)

        #expect(store.selectedSessionID == other.id)
    }

    @Test func aCreatedRowIsNotSelectedOnceTheUserMovedOn() throws {
        let existing = session(panes: [pane()])
        let other = session(panes: [pane()])
        _ = open([existing, other])
        store.selectSession(existing.id)
        let created = session(panes: [pane()])

        mirror.selectWhenShown(created.id, from: existing.id)
        store.selectSession(other.id)
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 2))

        #expect(store.selectedSessionID == other.id)
    }

    private func scratchPane(_ id: UUID = UUID()) -> CatalogPane {
        CatalogPane(identity: id, daemon: ZmxSupport.scratchDaemonName(for: id), endpoint: Self.endpoint)
    }

    private func withScratch(_ entry: CatalogSession, _ scratch: CatalogPane?, shown: Bool = true, ended: Bool = false) -> CatalogSessionFields {
        var fields = entry.fields
        fields.scratch = scratch.map { CatalogScratch(pane: $0, shown: shown) }
        if ended { fields.lifecycle = .ended }
        return fields
    }

    private func node(_ id: UUID) -> ControlSessionNode? {
        store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == id.uuidString }
    }

    private func counted(_ pane: CatalogPane, _ count: Int?) -> CatalogPane {
        var pane = pane
        pane.pendingMessages = count
        return pane
    }

    @Test func aRowReadsBackItsServersMailCountsWithNoReattachAndDropsThemAtZero() throws {
        let left = pane(), right = pane(), scratch = scratchPane()
        var entry = session(panes: [left, right])
        entry.fields = withScratch(entry, scratch, shown: false)
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let attaches = effects.needsAttach
        var fields = entry.fields
        fields.scratch?.pane.pendingMessages = 4

        delta(1, .paneChanged(counted(left, 2), session: entry.id))
        delta(2, .paneChanged(counted(right, 1), session: entry.id))
        delta(3, .sessionChanged(fields))
        let unrealized = node(entry.id)
        let surface = Surface()
        surface.paneToken = scratch.identity.uuidString
        row.scratchSurface = surface
        let realized = node(entry.id)
        delta(4, .paneChanged(counted(left, nil), session: entry.id))
        fields.scratch?.pane.pendingMessages = nil
        delta(5, .sessionChanged(fields))

        for loaded in [unrealized, realized] {
            #expect(loaded?.surfaces?.first { $0.kind == "left" }?.pendingMessages == 2)
            #expect(loaded?.surfaces?.first { $0.kind == "right" }?.pendingMessages == 1)
            #expect(loaded?.scratchPaneID == scratch.identity.uuidString)
            #expect(loaded?.scratchPendingMessages == 4)
        }
        #expect(node(entry.id)?.surfaces?.first { $0.kind == "left" }?.pendingMessages == nil)
        #expect(node(entry.id)?.scratchPendingMessages == nil)
        #expect(effects.needsAttach == attaches)
        #expect(!surface.tornDown)
        #expect(row.scratchSurface === surface)
    }

    @Test func aReplacedScratchDropsTheOldCountAndAnEndedRowsScratchKeepsCounting() throws {
        let old = scratchPane(), new = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, counted(old, 2))))

        delta(2, .sessionChanged(withScratch(entry, new)))
        let replaced = node(entry.id)
        delta(3, .sessionChanged(withScratch(entry, counted(new, 3), ended: true)))

        #expect(replaced?.scratchPaneID == new.identity.uuidString)
        #expect(replaced?.scratchPendingMessages == nil)
        #expect(node(entry.id)?.ended == true)
        #expect(node(entry.id)?.scratchPendingMessages == 3)
    }

    @Test func aShownServerScratchAttachesItsDaemonOnTheRow() throws {
        let scratch = scratchPane()
        var entry = session(panes: [pane()])
        entry.fields = withScratch(entry, scratch)

        _ = open([entry])

        let row = try #require(store.session(withID: entry.id))
        #expect(row.scratchDaemon == Session.ScratchDaemon(identity: scratch.identity, shown: true))
        #expect(row.scratchActive)
        #expect(row.scratchCommand == "attach box \(scratch.daemon)")
        #expect(store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == entry.id.uuidString }?.scratchBacked == true)
    }

    @Test func aHiddenServerScratchKeepsItsSurfaceAndAGoneOneClosesIt() throws {
        let scratch = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, scratch)))
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.scratchSurface = surface

        delta(2, .sessionChanged(withScratch(entry, scratch, shown: false)))

        #expect(!row.scratchActive)
        #expect(!surface.tornDown)
        #expect(row.scratchDaemon?.shown == false)

        delta(3, .sessionChanged(withScratch(entry, nil)))

        #expect(surface.tornDown)
        #expect(row.scratchSurface == nil)
        #expect(row.scratchDaemon == nil)
        #expect(store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == entry.id.uuidString }?.scratchBacked == nil)
    }

    @Test func aReplacedServerScratchClosesTheOldSurfaceAndAttachesTheNewDaemon() throws {
        let old = scratchPane(), new = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, old)))
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.scratchSurface = surface
        row.scratchCommand = nil

        delta(2, .sessionChanged(withScratch(entry, new)))

        #expect(surface.tornDown)
        #expect(row.scratchActive)
        #expect(row.scratchCommand == "attach box \(new.daemon)")
        #expect(row.scratchDaemon?.identity == new.identity)
    }

    @Test func anEndedRowKeepsItsPresentationWhileItsScratchRuns() throws {
        let scratch = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, scratch)))

        delta(2, .sessionChanged(withScratch(entry, scratch, ended: true)))

        #expect(store.session(withID: entry.id)?.ended == true)
        #expect(effects.ended.isEmpty)

        delta(3, .sessionChanged(withScratch(entry, nil, ended: true)))

        #expect(effects.ended == [entry.id])
    }

    @Test func anEndedRowWithAScratchStartsItsPresentationWhenItArrives() {
        var entry = session(panes: [], ended: true)
        entry.fields = withScratch(entry, scratchPane(), ended: true)

        _ = open([entry])

        #expect(effects.added == [entry.id])
    }

    @Test(arguments: [false, true])
    func anEndedRowThatGainsAScratchTakesItsEndpointAndKeepsItsPanes(startedLive: Bool) throws {
        let entry = session(panes: startedLive ? [pane()] : [], ended: !startedLive)
        let id = UUID()
        let scratch = CatalogPane(identity: id, daemon: ZmxSupport.scratchDaemonName(for: id),
                                  endpoint: ControlZmxEndpoint(executable: "/srv/other-zmx", socketDirectory: "/run/other"))
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let before = try #require(row.remotePresentation?.binding)
        if !startedLive { #expect(before.origin == nil) }

        delta(1, .sessionChanged(withScratch(entry, scratch, ended: true)))

        let binding = try #require(row.remotePresentation?.binding)
        #expect(binding.origin?.endpoint == scratch.endpoint)
        #expect(binding.daemonsByPane == before.daemonsByPane)
        #expect(binding.remoteSessionID == before.remoteSessionID)
        #expect(binding.presentationVersion == before.presentationVersion)
        #expect(binding.catalogOwned == before.catalogOwned)
        #expect(binding.originHeadless == before.originHeadless)

        let moved = CatalogPane(identity: id, daemon: scratch.daemon,
                                endpoint: ControlZmxEndpoint(executable: "/srv/moved-zmx", socketDirectory: "/run/moved"))
        delta(2, .sessionChanged(withScratch(entry, moved, ended: true)))
        #expect(row.remotePresentation?.binding.origin?.endpoint == moved.endpoint)
        #expect(row.remotePresentation?.binding.daemonsByPane == before.daemonsByPane)

        delta(3, .sessionChanged(withScratch(entry, nil, ended: true)))
        #expect(row.remotePresentation?.binding.origin?.endpoint == moved.endpoint)
        #expect(row.remotePresentation?.binding.daemonsByPane == before.daemonsByPane)
    }

    @Test(arguments: [true, false])
    func aServerScratchStatusLandsOnTheScratch(byIdentity: Bool) throws {
        let scratch = scratchPane()
        var entry = session(panes: [pane()])
        entry.fields = withScratch(entry, scratch)
        _ = open([entry])
        let pane: PresentationPane = byIdentity ? .identity(scratch.identity) : .scratch

        store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: pane, changedAt: nil),
                                forSession: entry.id)

        let row = try #require(store.session(withID: entry.id))
        #expect(row.agentIndicator.statusPane == .scratch)
        #expect(row.remotePresentation?.statusOwnerResolved == true)
    }

    @Test func closingARowNeverEndsItsServerScratchHere() throws {
        let scratch = scratchPane()
        var entry = session(panes: [pane()])
        entry.fields = withScratch(entry, scratch)
        _ = open([entry])

        store.closeSession(entry.id)

        #expect(!finalized.ids.contains(scratch.identity))
    }

    @Test func anEndedRowKeepsItsScratchStatusAndLosesItWithTheScratch() throws {
        let scratch = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, scratch)))
        store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: .scratch, changedAt: nil),
                                forSession: entry.id)
        let row = try #require(store.session(withID: entry.id))

        delta(2, .sessionChanged(withScratch(entry, scratch, ended: true)))

        #expect(row.agentIndicator.status == .blocked)

        delta(3, .sessionChanged(withScratch(entry, nil, ended: true)))

        #expect(row.agentIndicator.status == .idle)
        #expect(effects.ended == [entry.id])
    }

    @Test func aStoppedScratchAttachKeepsItsScreenAndStatusAndIsReplacedOnce() throws {
        let scratch = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, scratch)))
        let row = try #require(store.session(withID: entry.id))
        let stopped = Surface()
        row.scratchSurface = stopped
        row.scratchCommand = nil
        store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: .scratch, changedAt: nil),
                                forSession: entry.id)
        let generation = row.scratchGeneration

        #expect(mirror.scratchAttachmentStopped(of: entry.id) == scratch.identity)
        #expect(!stopped.tornDown)
        #expect(row.scratchActive)

        #expect(mirror.replaceScratchAttachment(of: entry.id, identity: scratch.identity))

        #expect(stopped.tornDown)
        #expect(row.scratchSurface == nil)
        #expect(row.scratchActive)
        #expect(row.scratchCommand == "attach box \(scratch.daemon)")
        #expect(row.scratchGeneration == generation + 1)
        #expect(row.agentIndicator.status == .blocked)
        #expect(!mirror.replaceScratchAttachment(of: entry.id, identity: scratch.identity))

        delta(2, .sessionChanged(withScratch(entry, nil)))

        #expect(!row.scratchActive)
        #expect(row.scratchDaemon == nil)
        #expect(row.agentIndicator.status == .idle)
    }

    @Test func aHiddenStoppedScratchIsReplacedHiddenAndAttachesWhenShown() throws {
        let scratch = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, scratch, shown: false)))
        let row = try #require(store.session(withID: entry.id))
        row.scratchSurface = Surface()

        _ = mirror.scratchAttachmentStopped(of: entry.id)
        #expect(mirror.replaceScratchAttachment(of: entry.id, identity: scratch.identity))
        #expect(!row.scratchActive)

        delta(2, .sessionChanged(withScratch(entry, scratch)))

        #expect(row.scratchActive)
        #expect(row.scratchCommand == "attach box \(scratch.daemon)")
    }

    @Test func aStoppedScratchIsNotReplacedOnceItsScratchChangedOrClosed() throws {
        let old = scratchPane(), new = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, old)))
        let row = try #require(store.session(withID: entry.id))
        row.scratchSurface = Surface()
        _ = mirror.scratchAttachmentStopped(of: entry.id)

        store.closeScratch(row.id)

        #expect(!mirror.replaceScratchAttachment(of: entry.id, identity: old.identity))

        row.scratchSurface = Surface()
        _ = mirror.scratchAttachmentStopped(of: entry.id)
        delta(2, .sessionChanged(withScratch(entry, new)))

        #expect(!mirror.replaceScratchAttachment(of: entry.id, identity: old.identity))
        #expect(mirror.scratchAttachmentStopped(of: UUID()) == nil)
    }

    @Test func aMacOriginsRowsAreNotHeadless() throws {
        let single = session(panes: [pane()])
        mirror.checkVersions(nil, mac: Self.versions, app: nil)

        _ = open([single])

        let row = try #require(store.session(withID: single.id))
        #expect(row.remotePresentation?.binding.originHeadless == false)
        #expect(row.remotePresentation?.binding.catalogOwned == true)
    }

    private func reopen(claimOnOpen: Bool, mac: Bool = true) {
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(),
                                     claimOnOpen: claimOnOpen)
        if mac { mirror.checkVersions(nil, mac: Self.versions, app: nil) }
    }

    private func attach(_ pane: CatalogPane, claim: Bool = false) -> String { "attach box \(pane.daemon)\(claim ? " claim" : "")" }

    @Test func onlyTheFirstSnapshotOffersEachShownPaneItsSavedLead() throws {
        let left = pane(), right = pane(), hiddenPane = pane(), laterPane = pane()
        let split = session(panes: [left, right])
        let hidden = session(panes: [hiddenPane])
        let later = session(panes: [laterPane])
        let saved: [UUID: RemoteWindowViewState.SessionView] = [
            split.id: .init(leads: [left.identity: "n1"]), hidden.id: .init(leads: [hiddenPane.identity: "n2"]),
            later.id: .init(leads: [laterPane.identity: "n3"]),
        ]
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects,
                                     viewState: RemoteWindowViewState(sessions: saved, detachedSessions: [hidden.id]))

        _ = open([split, hidden])
        _ = mirror.receive(.snapshot(snapshot([split, hidden, later], rev: 1)))

        #expect(store.session(withID: later.id) != nil)
        #expect(effects.reclaims == [left.identity: "n1"])
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: left.identity) == nil)
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: hiddenPane.identity) == nil)
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: laterPane.identity) == nil)
    }

    @Test func aMacWindowTheUserOpenedClaimsTheLeadOfItsFirstRowsOnly() throws {
        reopen(claimOnOpen: true)
        let left = pane(), right = pane()
        let split = session(panes: [left, right])
        let later = session(panes: [pane()])

        _ = open([split])
        delta(1, .sessionAdded(later, workspace: workspaceID, index: 1))

        let row = try #require(store.session(withID: split.id))
        #expect(row.initialCommand == attach(left, claim: true))
        #expect(row.splitInitialCommand == attach(right, claim: true))
        #expect(store.session(withID: later.id)?.initialCommand == attach(later.panes[0]))
    }

    @Test func aRowShownWhenTheWindowOpenedLeavesItsStoppedPaneToTheOrigin() throws {
        reopen(claimOnOpen: true)
        let left = pane()
        var right = pane()
        right.held = true
        let row = session(panes: [left, right])

        _ = open([row])
        right.held = nil
        delta(1, .paneChanged(right, session: row.id))

        let local = try #require(store.session(withID: row.id))
        #expect(local.initialCommand == attach(left, claim: true))
        #expect(local.splitInitialCommand == attach(right))
    }

    @Test(arguments: [(false, true), (true, false)])
    func noRowClaimsWithoutAUserOpenOrFromAServer(claimOnOpen: Bool, mac: Bool) {
        reopen(claimOnOpen: claimOnOpen, mac: mac)
        let single = session(panes: [pane()])

        _ = open([single])

        #expect(store.session(withID: single.id)?.initialCommand == attach(single.panes[0]))
    }

    @Test func anEmptyFirstSnapshotSpendsTheOpenClaim() {
        reopen(claimOnOpen: true)
        let created = session(panes: [pane()])

        _ = open([])
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 0))

        #expect(store.session(withID: created.id)?.initialCommand == attach(created.panes[0]))
    }

    @Test func aReconnectSnapshotClaimsNothing() {
        reopen(claimOnOpen: true)
        let arrived = session(panes: [pane()])
        _ = open([])

        mirror.subscribing()
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e2", versions: Self.versions)))
        _ = mirror.receive(.snapshot(snapshot([arrived], epoch: "e2")))

        #expect(store.session(withID: arrived.id)?.initialCommand == attach(arrived.panes[0]))
    }

    @Test func aRowThisMacCreatedClaimsWhenItArrivesAfterTheReply() {
        reopen(claimOnOpen: false)
        let created = session(panes: [pane()])
        _ = open([])

        mirror.claimLeadWhenShown(created.id)
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 0))

        #expect(store.session(withID: created.id)?.initialCommand == attach(created.panes[0], claim: true))
    }

    @Test func aRowThisMacCreatedAlreadyShownClaimsItsUnstartedPaneAndHandsTheRunningOneToTheApp() throws {
        reopen(claimOnOpen: false)
        let left = pane(), right = pane()
        let created = session(panes: [left, right])
        _ = open([created])
        let row = try #require(store.session(withID: created.id))
        row.surface = Surface()

        mirror.claimLeadWhenShown(created.id)

        #expect(effects.claimed == [left.identity])
        #expect(row.initialCommand == attach(left))
        #expect(row.splitInitialCommand == attach(right, claim: true))
    }

    @Test func aReconnectDropsAClaimStillWaitingForItsRow() {
        reopen(claimOnOpen: false)
        let created = session(panes: [pane()])
        _ = open([])
        mirror.claimLeadWhenShown(created.id)

        mirror.subscribing()
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e2", versions: Self.versions)))
        _ = mirror.receive(.snapshot(snapshot([created], epoch: "e2")))

        #expect(store.session(withID: created.id)?.initialCommand == attach(created.panes[0]))
    }

    @Test func aServerWindowsCreatedRowClaimsNothing() {
        reopen(claimOnOpen: false, mac: false)
        let created = session(panes: [pane()])
        _ = open([])

        mirror.claimLeadWhenShown(created.id)
        delta(1, .sessionAdded(created, workspace: workspaceID, index: 0))

        #expect(store.session(withID: created.id)?.initialCommand == attach(created.panes[0]))
        #expect(effects.claimed.isEmpty)
    }

    private func held(_ pane: CatalogPane) -> CatalogPane {
        var copy = pane
        copy.held = true
        return copy
    }

    @Test func aHeldPaneOfALiveRowShowsItsEndInItsOwnSlotAndTheOtherAttaches() throws {
        let left = pane(), right = pane()
        let row = session(panes: [left, held(right)])

        _ = open([row])

        let local = try #require(store.session(withID: row.id))
        #expect(local.initialCommand == attach(left))
        #expect(local.hasSplit && local.splitPaneIdentity == right.identity)
        #expect(local.splitInitialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(local.catalogPaneHeld(right.identity) && !local.catalogPaneHeld(left.identity))
    }

    @Test func anEndedRowCarryingHeldPanesKeepsBothSlotsColdAndOnReconnect() throws {
        let left = pane(), right = pane()
        let row = session(panes: [held(left), held(right)], ended: true)

        _ = open([row])
        let cold = try #require(store.session(withID: row.id))
        let coldSplit = (cold.hasSplit, cold.splitPaneIdentity, cold.splitInitialCommand)
        mirror.subscribing()
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e2", versions: Self.versions)))
        _ = mirror.receive(.snapshot(snapshot([row], epoch: "e2")))
        let again = try #require(store.session(withID: row.id))

        #expect(cold.ended && cold.initialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(coldSplit.0 && coldSplit.1 == right.identity && coldSplit.2 == RemoteSession.endedCommand(host: "box"))
        #expect(again === cold && again.hasSplit && again.splitPaneIdentity == right.identity)
        #expect(effects.needsAttach.isEmpty)
    }

    @Test func aPaneThatStopsKeepsItsScreenAndOneThatComesBackAttachesAgain() throws {
        let left = pane(), right = pane()
        let row = session(panes: [left, right])
        _ = open([row])
        let local = try #require(store.session(withID: row.id))
        local.surface = Surface()

        delta(1, .paneChanged(held(left), session: row.id))
        delta(2, .paneChanged(held(right), session: row.id))
        let stopped = (local.surface != nil, local.splitInitialCommand, effects.needsAttach)
        delta(3, .paneChanged(left, session: row.id))
        delta(4, .paneChanged(right, session: row.id))

        #expect(stopped.0)
        #expect(stopped.1 == RemoteSession.endedCommand(host: "box"))
        #expect(stopped.2.isEmpty)
        #expect(effects.needsAttach == [left.identity])
        #expect(local.splitInitialCommand == attach(right))
        #expect(!local.catalogPaneHeld(left.identity) && !local.catalogPaneHeld(right.identity))
    }

    @Test func aMovedEndpointNeverAttachesAHeldPane() throws {
        let left = pane(), right = pane()
        let row = session(panes: [left, held(right)])
        _ = open([row])
        let local = try #require(store.session(withID: row.id))
        local.surface = Surface()
        local.splitSurface = Surface()
        let moved = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/run/other")
        var movedLeft = left, movedRight = held(right)
        movedLeft.endpoint = moved
        movedRight.endpoint = moved

        delta(1, .paneChanged(movedLeft, session: row.id))
        delta(2, .paneChanged(movedRight, session: row.id))

        #expect(effects.needsAttach == [left.identity])
    }

    @Test func anOpenClaimSkipsAHeldPane() throws {
        reopen(claimOnOpen: true)
        let left = pane(), right = pane()
        let row = session(panes: [left, held(right)])

        _ = open([row])
        let local = try #require(store.session(withID: row.id))
        local.surface = Surface()
        mirror.claimLeadWhenShown(row.id)

        #expect(local.splitInitialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(effects.claimed == [left.identity])
    }

    @Test func anEndedRowWhosePaneComesBackAttachesItAndPresentsAgainInTheOriginsDeltaOrder() throws {
        let left = pane(), right = pane()
        let row = session(panes: [held(left), held(right)], ended: true)
        _ = open([row])
        let local = try #require(store.session(withID: row.id))
        local.surface = Surface()
        var live = row.fields
        live.lifecycle = .live

        delta(1, .paneChanged(left, session: row.id))
        let whileEnded = effects.needsAttach
        delta(2, .sessionChanged(live))

        #expect(whileEnded.isEmpty)
        #expect(effects.needsAttach == [left.identity])
        #expect(local.splitInitialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(!local.ended)
        #expect(effects.added == [row.id])
    }

    @Test func anEndedRowWhosePaneComesBackBeforeItsSlotStartedGetsTheAttach() throws {
        let only = pane()
        let row = session(panes: [held(only)], ended: true)
        _ = open([row])
        var live = row.fields
        live.lifecycle = .live

        delta(1, .paneChanged(only, session: row.id))
        delta(2, .sessionChanged(live))

        #expect(store.session(withID: row.id)?.initialCommand == attach(only))
    }

    @Test func anEndedRowFollowsItsOriginsSplitHiddenSwappedAndRemoved() throws {
        let left = pane(), right = pane()
        let row = session(panes: [held(left), held(right)], ended: true)
        _ = open([row])
        let local = try #require(store.session(withID: row.id))
        var hidden = row.fields
        hidden.shown = false

        delta(1, .sessionChanged(hidden))
        let shownAfterHide = local.isSplit
        delta(2, .paneRemoved(left.identity, session: row.id))
        var promoted = hidden
        promoted.primary = right.identity

        delta(3, .sessionChanged(promoted))

        #expect(!shownAfterHide)
        #expect(local.paneIdentity == right.identity)
        #expect(!local.hasSplit)
        #expect(effects.needsAttach.isEmpty)
    }

    private var progressEvents: [ControlEventPayload] { events.drafts.filter { $0.kind == .progress }.map(\.payload) }

    @Test func aPrimaryTheOriginReplacedClearsItsProgressAsTheLeftPane() throws {
        let old = pane(), next = pane()
        let entry = session(panes: [old])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.fields.id))
        let surface = Surface()
        surface.paneToken = old.identity.uuidString
        row.surface = surface
        store.reportProgress(.update(PaneProgress(state: .set, percent: 10)), token: surface.paneToken, session: row)

        delta(1, .paneRemoved(old.identity, session: entry.fields.id))
        delta(2, .paneAdded(next, session: entry.fields.id))

        #expect(surface.tornDown)
        #expect(progressEvents.last?.transition == "cleared")
        #expect(progressEvents.last?.reason == "replaced")
        #expect(progressEvents.last?.pane == "left")
        #expect(store.progressNodes(of: row) == nil)
    }

    @Test func aStoppedScratchAttachReplacedClearsItsProgress() throws {
        let scratch = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, scratch)))
        let row = try #require(store.session(withID: entry.fields.id))
        let stopped = Surface()
        stopped.paneToken = scratch.identity.uuidString
        row.scratchSurface = stopped
        row.scratchCommand = nil
        store.reportProgress(.update(PaneProgress(state: .error, percent: nil)), token: stopped.paneToken, session: row)

        #expect(mirror.scratchAttachmentStopped(of: entry.fields.id) == scratch.identity)
        #expect(mirror.replaceScratchAttachment(of: entry.fields.id, identity: scratch.identity))

        #expect(progressEvents.last?.reason == "replaced")
        #expect(progressEvents.last?.pane == "scratch")
        #expect(store.progressNodes(of: row) == nil)
    }
}
