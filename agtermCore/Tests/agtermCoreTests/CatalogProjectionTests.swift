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

    private final class Surface: TerminalSurface {
        var isRealized = true
        var paneToken = ""
        var childExitHeld = false
        func teardown() {}
        func promoteToPrimaryPane() {}
    }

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

    @Test func aQuestionIsHeldOnlyWhenItsRowFitsOneFrameWithTheSessionsOwnStrings() throws {
        let session = try terminal(in: workspace())
        let ask = PendingAsk(id: "q", title: "Pick", message: String(repeating: "m", count: 100 * 1024),
                             buttons: [ControlAskButton(id: "send", label: "Send")])
        session.customName = String(repeating: "n", count: 60 * 1024)
        #expect(CatalogQuestion.fits(ask, pane: UUID(), in: session))
        session.customName = String(repeating: "n", count: 80 * 1024)
        #expect(!CatalogQuestion.fits(ask, pane: UUID(), in: session))
    }

    @Test func aSessionCarriesEveryPaneInOrderWithItsScratch() throws {
        let session = try terminal(in: workspace(), split: true)
        let scratch = UUID()

        let row = projection.session(session, scratch: Session.ScratchDaemon(identity: scratch, shown: true))

        #expect(row.panes.map(\.identity) == [session.paneIdentity, session.splitPaneIdentity])
        #expect(row.panes.map(\.daemon) == [ZmxSupport.daemonName(for: session.paneIdentity),
                                             ZmxSupport.daemonName(for: try #require(session.splitPaneIdentity))])
        #expect(row.panes.allSatisfy { $0.held == nil })
        #expect(row.fields.scratch?.pane.identity == scratch)
        #expect(row.fields.scratch?.shown == true)
        #expect(row.fields.lifecycle == .live)
        #expect(row.fields.axis == session.splitAxis.rawValue)
    }

    @Test func evidenceRunsOnlyClaimedRunningPanes() throws {
        let window = UUID()
        let running = UUID(), stopped = UUID(), orphan = UUID()
        let claims = [running, stopped].map {
            ZmxPaneClaim(paneIdentity: $0, pane: .left, pendingClose: false, windowID: window, windowName: "w",
                         windowState: .open, workspaceID: nil, workspaceName: nil, sessionID: UUID(), sessionName: nil)
        }
        let observed = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: running), clients: 1),
                        ZmxSessionRecord(name: ZmxSupport.daemonName(for: orphan), clients: 0)]

        let evidence = CatalogPaneEvidence(inventory: ZmxInventory.join(observed: observed, claims: claims, inventoryComplete: true))

        #expect(evidence.running == [running])
        #expect(evidence.runs(running))
        #expect(!evidence.runs(stopped))
        #expect(!evidence.runs(orphan))
    }

    @Test func aRowWhosePrimaryHasNotStartedIsLeftOut() throws {
        let session = try terminal(in: workspace())

        #expect(row(session) == nil)
    }

    @Test func aRowIsListedOnceItsPrimaryRuns() throws {
        let session = try terminal(in: workspace())
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity])

        let listed = try #require(row(session))

        #expect(listed.fields.lifecycle == .live)
        #expect(listed.panes.map(\.identity) == [session.paneIdentity])
        #expect(held(listed) == [false])
    }

    @Test func aRestartingPaneStaysListedAndRunning() throws {
        let session = try terminal(in: workspace())
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity])
        _ = rows()

        origin.evidence = CatalogPaneEvidence(restarting: [session.paneIdentity])

        let listed = try #require(row(session))
        #expect(listed.fields.lifecycle == .live)
        #expect(held(listed) == [false])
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

    @Test func aFirstCatalogListsAHeldPrimaryBesideItsRunningSplit() throws {
        let session = try terminal(in: workspace(), split: true)
        let split = try #require(session.splitPaneIdentity)

        origin.evidence = CatalogPaneEvidence(running: [split])

        let listed = try #require(row(session))
        #expect(listed.fields.lifecycle == .live)
        #expect(held(listed) == [true, false])
    }

    @Test func aFirstCatalogListsARowWhosePanesExitedHeldAsEnded() throws {
        let session = try terminal(in: workspace(), split: true)
        let primary = Surface(), split = Surface()
        primary.childExitHeld = true
        split.childExitHeld = true
        session.surface = primary
        session.splitSurface = split

        let listed = try #require(row(session))

        #expect(listed.fields.lifecycle == .ended)
        #expect(held(listed) == [true, true])
    }

    @Test func aFirstCatalogLeavesOutARowStillStarting() throws {
        let session = try terminal(in: workspace())
        session.surface = Surface()

        #expect(row(session) == nil)
    }

    @Test func aFirstCatalogListsARowWhoseOnlyRunningPaneIsItsScratchAsEnded() throws {
        let session = try terminal(in: workspace())
        let scratch = UUID()
        session.scratchDaemon = Session.ScratchDaemon(identity: scratch, shown: false)

        origin.evidence = CatalogPaneEvidence(running: [scratch])

        let listed = try #require(row(session))
        #expect(listed.fields.lifecycle == .ended)
        #expect(listed.fields.scratch?.pane.identity == scratch)
        #expect(held(listed) == [true])
    }

    @Test func aHeldSplitBesideARunningPrimaryStaysListedAsHeld() throws {
        let session = try terminal(in: workspace(), split: true)
        let split = try #require(session.splitPaneIdentity)
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity])

        let listed = try #require(row(session))

        #expect(listed.fields.lifecycle == .live)
        #expect(listed.panes.map(\.identity) == [session.paneIdentity, split])
        #expect(held(listed) == [false, true])
    }

    @Test func aRowWhosePanesAreAllHeldIsEndedWithBothPanes() throws {
        let session = try terminal(in: workspace(), split: true)
        let split = try #require(session.splitPaneIdentity)
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity, split])
        _ = rows()

        origin.evidence = CatalogPaneEvidence()

        let listed = try #require(row(session))
        #expect(listed.fields.lifecycle == .ended)
        #expect(listed.panes.map(\.identity) == [session.paneIdentity, split])
        #expect(held(listed) == [true, true])
    }

    @Test func aRowThatLeftTheStoreWaitsForItsDaemonWhenItComesBack() throws {
        let work = workspace()
        let session = try terminal(in: work)
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity])
        _ = rows()
        let index = try #require(store.workspaces.firstIndex { $0.id == work.id })
        store.workspaces[index].sessions.removeAll { $0.id == session.id }
        _ = rows()

        store.workspaces[index].sessions.append(session)
        origin.evidence = CatalogPaneEvidence()

        #expect(row(session) == nil)
    }

    @Test func aHiddenSplitWhoseDaemonRunsIsListedWithoutALocalAttach() throws {
        let session = try terminal(in: workspace(), split: true, shown: false)
        let split = try #require(session.splitPaneIdentity)
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity, split])

        let listed = try #require(row(session))

        #expect(listed.fields.shown == false)
        #expect(held(listed) == [false, false])
    }

    @Test func aRunningScratchIsListedAndAStoppedOneIsNot() throws {
        let session = try terminal(in: workspace())
        let scratch = UUID()
        session.scratchDaemon = Session.ScratchDaemon(identity: scratch, shown: false)
        session.scratchActive = true
        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity, scratch])

        #expect(row(session)?.fields.scratch == CatalogScratch(pane: projection.pane(scratch), shown: true))

        origin.evidence = CatalogPaneEvidence(running: [session.paneIdentity])
        #expect(row(session)?.fields.scratch == nil)
    }

    @Test func aRowAttachedFromAnotherHostIsLeftOut() throws {
        let work = workspace()
        let attached = try #require(store.addSession(toWorkspace: work.id, cwd: "/r", remoteHost: "box", remoteSessionID: "s1"))
        origin.evidence = CatalogPaneEvidence(running: [attached.paneIdentity])

        #expect(row(attached) == nil)
    }

    @Test func aPageRowIsListedWithItsPageAndNoPane() throws {
        let work = workspace()
        let page = try addPageRow(to: store, workspace: work.id,
                                  overlay: HtmlOverlay(source: .url(try #require(URL(string: "http://localhost:8080")))))

        let listed = try #require(row(page))

        #expect(listed.panes.isEmpty)
        #expect(listed.fields.page?.kind == "url")
        #expect(listed.fields.lifecycle == .live)
    }

    @Test func aCompanionIsListedOnlyWithItsParent() throws {
        let work = workspace()
        let parent = try terminal(in: work)
        let companion = try store.addCompanion(to: parent.id, options: CompanionOptions(cwd: "/c")).get()
        origin.evidence = CatalogPaneEvidence(running: [companion.paneIdentity])

        #expect(row(companion) == nil)

        origin.evidence = CatalogPaneEvidence(running: [companion.paneIdentity, parent.paneIdentity])
        #expect(rows().map(\.id) == [parent.id, companion.id])
    }

    @Test func anEmptyWorkspaceAndAWorkspaceOfStartingRowsAreKept() throws {
        let empty = workspace("empty")
        let starting = workspace("starting")
        _ = try terminal(in: starting)

        let workspaces = origin.workspaces(of: store, projection: projection)

        #expect(workspaces.map(\.id) == [empty.id, starting.id])
        #expect(workspaces.map(\.sessions.count) == [0, 0])
    }

    @Test func anEmptyWindowHasNoWorkspaces() {
        #expect(origin.workspaces(of: store, projection: projection).isEmpty)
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

    @Test(arguments: [false, true])
    func aLaterReadThatCouldNotReadAClaimedDaemonKeepsItsConfirmation(parked: Bool) {
        var confirmations = OriginConfirmations()
        let began = ContinuousClock.now
        let pane = UUID()
        let claim = ZmxPaneClaim(paneIdentity: pane, pane: .left, pendingClose: parked, windowID: UUID(), windowName: "w",
                                 windowState: .open, workspaceID: nil, workspaceName: nil, sessionID: UUID(), sessionName: nil)
        let unreadable = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: pane), clients: nil)]
        confirmations.confirm(pane, at: began)
        let later = began.advanced(by: .milliseconds(10))

        #expect(confirmations.applied(readBegan: later, inventory: ZmxInventory.join(observed: unreadable, claims: [claim],
                                                                                     inventoryComplete: true)) == [pane])
        #expect(confirmations.applied(readBegan: later, inventory: ZmxInventory.join(observed: [], claims: [claim],
                                                                                     inventoryComplete: true)).isEmpty)
    }

    @Test func anUnreadableDaemonNoPaneClaimsRetiresTheConfirmation() {
        var confirmations = OriginConfirmations()
        let began = ContinuousClock.now
        let pane = UUID()
        confirmations.confirm(pane, at: began)
        let orphan = ZmxInventory.join(observed: [ZmxSessionRecord(name: ZmxSupport.daemonName(for: pane), clients: nil)],
                                       claims: [], inventoryComplete: true)

        #expect(confirmations.applied(readBegan: began.advanced(by: .milliseconds(10)), inventory: orphan).isEmpty)
    }

    @Test func onlyAnActivityProjectionCarriesContextAndStatus() throws {
        let session = try terminal(in: workspace(), split: true)
        session.context = "build"
        session.agentIndicator = AgentIndicator(status: .blocked, color: "#ff0000", statusPane: .right)
        var activity = projection
        activity.activity = true

        let plain = projection.session(session, scratch: nil).fields
        let fields = activity.session(session, scratch: nil).fields

        #expect(plain.context == nil && plain.status == nil)
        #expect(fields.context == "build")
        #expect(fields.status == CatalogStatus(state: .blocked, pane: .identity(try #require(session.splitPaneIdentity)), color: "#ff0000"))
    }

    @Test func onlyAnActivityProjectionCarriesWhenTheStatusTookItsValueIdleIncluded() throws {
        let session = try terminal(in: workspace())
        var activity = projection
        activity.activity = true
        #expect(activity.session(session, scratch: nil).fields.statusSince == nil)

        session.statusSince = Date(timeIntervalSince1970: 1_700_000_000)

        #expect(activity.session(session, scratch: nil).fields.status == nil)
        #expect(activity.session(session, scratch: nil).fields.statusSince == 1_700_000_000)
        #expect(projection.session(session, scratch: nil).fields.statusSince == nil)
    }

    @Test func anIdleSessionCarriesNoStatusAndAScratchOwnerTravelsAsTheScratch() throws {
        let session = try terminal(in: workspace())
        var activity = projection
        activity.activity = true
        #expect(activity.session(session, scratch: nil).fields.status == nil)

        session.agentIndicator = AgentIndicator(status: .active, statusPane: .scratch)

        #expect(activity.session(session, scratch: nil).fields.status == CatalogStatus(state: .active, pane: .scratch))
    }
}
