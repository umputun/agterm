import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreRemoteOverlayTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []
        var stalls = false

        func offer(_ frame: PresentationFrame) -> Bool {
            guard !stalls else { return false }
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }
    }

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_789_000_000)
    }

    static let context = OverlayLaunchContext(command: "revdiff", cwd: "/tmp", sessionEnvironment: [:])

    final class Drafts {
        var kinds: [ControlEventKind] = []
    }

    let store: AppStore
    let drafts = Drafts()
    let hub = PresentationHub(staleTimeout: 30)
    let clock = Clock()
    let jobs: OverlayJobs
    let presenter = Sink()

    init() {
        let clock = clock
        let drafts = drafts
        jobs = OverlayJobs(now: { clock.now })
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        store = AppStore(persistence: PersistenceStore(directory: dir),
                         controlEventSink: { drafts.kinds.append($0.kind) }, paneFinalizer: nil, daemonProbe: { _ in .running(42) })
    }

    @Test func twoViewersEachGetTheirPanesOverlayAndOnlyItsOwnerAnswersIt() throws {
        let (session, _) = try origin(split: true)
        let left = try claimant(session, leads: [session.paneIdentity])
        let right = try claimant(session, leads: [try #require(session.splitPaneIdentity)])

        let leftJob = try job(of: open(session, pane: .left))
        let rightJob = try job(of: open(session, pane: .right))

        #expect(requests(left.sink) == [leftJob])
        #expect(requests(right.sink) == [rightJob])
        #expect(requests(presenter).isEmpty)
        store.rejectRemoteOverlay(rightJob, forSession: session.id, from: left.gen)
        store.remoteOverlaySurfaceClosed(rightJob, forSession: session.id, from: left.gen)
        #expect(session.remoteOverlays.slot(.right)?.job == rightJob)
        store.rejectRemoteOverlay(rightJob, forSession: session.id, from: right.gen)
        #expect(session.remoteOverlays.slot(.right) == nil)
        #expect(session.remoteOverlays.slot(.left)?.job == leftJob)
    }

    @Test func aPanelRefusedClosedOrLosingItsViewerFreesTheSlotForTheNextOne() throws {
        let (session, _) = try origin(split: true)
        let workspace = try #require(store.workspaces.first).id
        let shown = try #require(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let viewer = try claimant(session, leads: [session.paneIdentity], kinds: [PresentationHub.leadReportKind, PresentationHub.sessionPanelKind])

        #expect(openPanel(showing: shown, over: session) == nil)
        store.rejectRemoteOverlay(try #require(panels(viewer.sink).last).job, forSession: session.id, from: viewer.gen)
        #expect(openPanel(showing: shown, over: session) == nil)
        #expect(openPanel(showing: shown, over: session) == OverlayResultError.slotTaken)
        store.remoteOverlaySurfaceClosed(try #require(panels(viewer.sink).last).job, forSession: session.id, from: viewer.gen)
        #expect(openPanel(showing: shown, over: session) == nil)
        #expect(panels(viewer.sink).last?.panes == [shown.paneIdentity])
        #expect(!session.overlayActive)

        hub.unsubscribe(viewer.id)
        #expect(session.remoteOverlays.slot(nil) == nil)
    }

    @Test func aPanelIsRefusedWhereTheViewerCannotShowIt() throws {
        let (session, _) = try origin()
        let workspace = try #require(store.workspaces.first).id
        let shown = try #require(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let old = try claimant(session, leads: [session.paneIdentity])
        #expect(openPanel(showing: shown, over: session) == SessionPanelError.oldViewer)
        #expect(session.remoteOverlays.slots.isEmpty)
        hub.unsubscribe(old.id)

        _ = try claimant(session, leads: [session.paneIdentity], kinds: [PresentationHub.leadReportKind, PresentationHub.sessionPanelKind])
        let row = try addAttachedRow(to: store, workspace: workspace)
        setLead(.leader, pane: row.paneIdentity)
        #expect(openPanel(showing: row, over: session) == SessionPanelError.thirdHost)
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func hidingOverlaysLeavesThePaneOverlayUnderAPanelOnAnotherMacAlone() throws {
        let (session, _) = try origin()
        let workspace = try #require(store.workspaces.first).id
        let shown = try #require(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        _ = try claimant(session, leads: [session.paneIdentity], kinds: [PresentationHub.leadReportKind, PresentationHub.sessionPanelKind])
        session.setPaneOverlay(PaneOverlay(command: "hub", cwd: "/"), pane: .left)
        #expect(openPanel(showing: shown, over: session) == nil)

        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .toggle) == .remote)
        #expect(!session.overlayHidden(.left))
        #expect(store.applyOverlayVisibility(session.id, pane: .left, mode: .hide) == nil)
    }

    @Test func aPanelHandsAQuestionBackOnceForAStateThatStillListsIt() throws {
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)
        let pane = UUID(), other = UUID()
        var sent: [PresentationPanelTyped] = []
        store.onOriginFrame = { _, body in
            if case .panelTyped(let typed) = body { sent.append(typed) }
            return true
        }
        let panel = SessionPanel(session: UUID(), name: "s", panes: [pane, other].map { SessionPanel.Pane(sourcePane: $0, source: .local(daemon: "")) },
                                 axis: .leftRight, ratio: 0.5, secondFocused: false)
        let held = PresentationPanelState(held: [pane], title: nil)
        let request = PresentationSessionPanel(job: "j", panel: panel, sizePercent: 95, points: OverlayPointSize(), follow: false, state: held)
        #expect(store.presentReplicaPanel(request, forSession: row.id) { _ in })

        #expect(!store.handBackPanelQuestion(pane: other, forSession: row.id))
        #expect(store.handBackPanelQuestion(pane: pane, forSession: row.id))
        store.applyPanelState(PresentationPanelUpdate(job: "j", state: held), forSession: row.id)
        #expect(!store.handBackPanelQuestion(pane: pane, forSession: row.id))
        #expect(sent == [PresentationPanelTyped(job: "j", pane: pane, keystroke: nil)])
    }

    @Test func aQuestionHeldUnderAnOpenPanelReachesItsViewerAndEndsWithTheKeyTypedThere() async throws {
        let (session, _) = try origin()
        let workspace = try #require(store.workspaces.first).id
        let shown = try #require(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let kinds = [PresentationHub.leadReportKind, PresentationHub.sessionPanelKind]
        let viewer = try claimant(session, leads: [session.paneIdentity], kinds: kinds)
        let questions = HeldQuestions()
        store.heldQuestions = questions
        #expect(openPanel(showing: shown, over: session) == nil)
        let job = try #require(panels(viewer.sink).last).job
        let states = { viewer.sink.bodies.compactMap { if case .panelState(let update) = $0 { update.state.held } else { nil } } }

        questions.hold(PendingAsk(id: "q", title: "t", message: "m", buttons: []), session: shown.id, pane: shown.paneIdentity, window: UUID())
        for _ in 0..<200 where states().isEmpty { await Task.yield() }
        #expect(states() == [[shown.paneIdentity]])

        let typed = PresentationPanelTyped(job: job, pane: shown.paneIdentity, keystroke: nil)
        #expect(store.sessionTyped(typed, over: session.id, from: viewer.gen + 1000) == nil)
        let id = try #require(store.sessionTyped(typed, over: session.id, from: viewer.gen))
        store.applyPanelTyped(typed, forSession: id, reset: .firstKey, badgeReset: .firstKey)
        #expect(questions.held.isEmpty)
        for _ in 0..<200 where states().count < 2 { await Task.yield() }
        #expect(states().last == [])
    }

    private func openPanel(showing shown: Session, over session: Session) -> String? {
        store.openPanel(session.id, showing: shown.id, in: store, options: ControlSessionPanelOpenOptions(
            session: shown.id.uuidString, sizePercent: 95, points: OverlayPointSize(), titleBar: true, follow: false)) { [store] in
                store.panelState(of: $0, window: nil)
            }
    }

    private func panels(_ sink: Sink) -> [PresentationSessionPanel] {
        sink.bodies.compactMap { if case .panelRequest(let request) = $0 { request } else { nil } }
    }

    @Test func aScratchOverlayReachesTheViewerLeadingTheScratchButNeverAnOlderOne() throws {
        let (session, _) = try origin()
        let scratch = UUID()
        store.toggleScratch(session.id)
        session.scratchSurface = SpySurface()
        store.recordLiveScratch(session.id, identity: scratch)
        setLead(.follower, pane: scratch)
        let older = try claimant(session, leads: [scratch])
        #expect(open(session, pane: .scratch) == .notPresented)
        #expect(requests(older.sink).isEmpty)
        #expect(store.remotelyPresented(session, pane: scratch) == nil)

        let viewer = try claimant(session, leads: [scratch], kinds: [PresentationHub.leadReportKind, PresentationHub.scratchOverlayKind])
        let job = try job(of: open(session, pane: .scratch))
        #expect(requests(viewer.sink) == [job])
        _ = jobs.claim(job) {}
        jobs.started(job)
        jobs.finish(job, .exited(3))
        #expect(session.scratchOverlayExitCode == 3)

        #expect(store.remotelyPresented(session, pane: scratch) == true)
        store.toggleScratch(session.id)
        #expect(store.remotelyPresented(session, pane: scratch) == nil)
    }

    private func claimant(_ session: Session, leads: [UUID],
                          kinds: [String] = [PresentationHub.leadReportKind]) throws -> (id: PresentationHub.SubscriberID, gen: Int, sink: Sink) {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let gen = sink.frames[0].gen
        hub.receive(PresentationFrame(gen: gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: leads))), from: id)
        return (id, gen, sink)
    }

    private func requests(_ sink: Sink) -> [String] {
        sink.bodies.compactMap { if case .overlayRequest(let request) = $0 { request.job } else { nil } }
    }

    private func origin(presented: Bool = true, split: Bool = false,
                        kinds: [String] = []) throws -> (Session, PresentationHub.SubscriberID?) {
        store.presentationHub = hub
        store.overlayJobs = jobs
        jobs.onFinished = { [store] in store.finishRemoteOverlay($0) }
        hub.onOwnerLost = { [store] session, owner in store.remoteOverlayOwnerLost(forSession: session, owner: owner) }
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        if split { store.toggleSplit(session.id) }
        setLead(.follower, pane: session.paneIdentity)
        if let pane = session.splitPaneIdentity { setLead(.follower, pane: pane) }
        guard presented else { return (session, nil) }
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: presenter) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return (session, id)
    }

    private func open(_ session: Session, pane: OverlayPane? = nil, size: Int? = nil, wait: Bool = false,
                      points: OverlayPointSize = OverlayPointSize()) -> RemoteOverlayOpen {
        store.openRemoteOverlay(session.id, options: ControlSessionOverlayOpenOptions(
            command: "revdiff", cwd: nil, wait: wait, sizePercent: size, backgroundColor: "#102030", follow: true, pane: pane,
            points: points), context: Self.context)
    }

    private func job(of result: RemoteOverlayOpen) throws -> String {
        guard case .opened(let job) = result else { throw OpenFailed() }
        return job
    }

    private struct OpenFailed: Error {}

    private func setLead(_ role: ZmxLeadRole?, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let role, let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: pane)
        }
    }

    @Test(arguments: [nil, .unowned, .leader, .follower] as [ZmxLeadRole?],
          [nil, .unowned, .leader, .follower] as [ZmxLeadRole?])
    func aSessionOverlayFollowsThePrimaryPaneOnly(left: ZmxLeadRole?, right: ZmxLeadRole?) throws {
        let (session, _) = try origin(split: true)
        setLead(left, pane: session.paneIdentity)
        setLead(right, pane: try #require(session.splitPaneIdentity))
        let remote = left == .follower

        let result = open(session)

        if remote {
            _ = try job(of: result)
        } else {
            #expect(result == .notPresented)
            #expect(session.remoteOverlays.slots.isEmpty)
            #expect(!presenter.bodies.contains { if case .overlayRequest = $0 { true } else { false } })
        }
    }

    @Test func anExitCodeLandsInTheSlotResultAndFreesTheSlot() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))
        _ = jobs.claim(job) {}
        jobs.started(job)

        jobs.finish(job, .exited(3))

        #expect(session.overlayExitCode == 3)
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    private func presentAgain(_ session: Session) throws -> Sink {
        let sink = Sink()
        let id = try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [], mode: .presenter),
                                   sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return sink
    }

    @Test func losingThePresenterCancelsAnUnclaimedJobAndALateClaimLaunchesNothing() throws {
        let (session, id) = try origin()
        let job = try job(of: open(session))

        hub.unsubscribe(try #require(id))

        #expect(jobs.job(job)?.state == .finished(.canceled))
        #expect(jobs.claim(job) {} == nil)
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func aRunningJobKeepsItsSlotAcrossAReconnectAndFreesItOnItsOutcome() throws {
        let (session, id) = try origin()
        let job = try job(of: open(session, wait: true))
        _ = jobs.claim(job) {}
        jobs.started(job)

        hub.unsubscribe(try #require(id))
        _ = try presentAgain(session)
        #expect(session.remoteOverlays.slot(nil)?.job == job)
        jobs.finish(job, .exited(0))

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(session.overlayExitCode == 0)
    }

    @Test func aCloseAfterTheStreamBrokeStillReachesTheRunningJob() throws {
        let (session, id) = try origin()
        let job = try job(of: open(session))
        var reached = 0
        _ = jobs.claim(job) { reached += 1 }
        jobs.started(job)
        hub.unsubscribe(try #require(id))

        #expect(store.closeRemoteOverlay(session.id, pane: nil))
        #expect(reached == 1)
        jobs.finish(job, .canceled)

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(session.remoteOverlays.failure(nil) == "canceled")
    }

    @Test(arguments: [false, true])
    func aClaimThatNeverStartsAfterTheLossEndsUnknownAndFreesTheSlot(_ reconnect: Bool) throws {
        let (session, id) = try origin()
        let job = try job(of: open(session))
        _ = jobs.claim(job) {}

        hub.unsubscribe(try #require(id))
        if reconnect { _ = try presentAgain(session) }
        clock.now = clock.now.addingTimeInterval(OverlayJobs.startWindow)
        jobs.expire()

        #expect(jobs.job(job)?.state == .finished(.unknown))
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(session.remoteOverlays.failure(nil) == "unknown")
    }

    // regression: a soft-closed source left the store before loss cleanup could find it, and undo brought the slots back
    @Test func softClosingTheSourceEndsItsJobsAndUndoRestoresNoReservation() throws {
        let (session, _) = try origin(split: true)
        let unclaimed = try job(of: open(session))
        let running = try job(of: open(session, pane: .right, wait: true))
        var reached = 0
        _ = jobs.claim(running) { reached += 1 }
        jobs.started(running)

        #expect(store.softCloseSession(session.id))

        #expect(presenter.bodies.contains(.overlayClose(PresentationOverlayChange(job: unclaimed))))
        #expect(presenter.bodies.contains(.overlayClose(PresentationOverlayChange(job: running))))
        #expect(jobs.claim(unclaimed) {} == nil)
        #expect(reached == 1)
        jobs.finish(running, .exited(0))
        #expect(store.undoPendingClose())
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(session.remoteOverlays.failure(nil) == nil)
        #expect(session.paneOverlayExitCode(.right) == nil)
    }

    private func writeProgress(_ session: Session, _ report: ProgressReport, pane: TerminalZoomSurface = .overlay)
        -> Result<TerminalZoomSurface, ProgressWriteRefusal> {
        store.writeProgress(ControlProgressWrite(report: report, pane: pane), session: session)
    }

    private var jobProgress: [PresentationJobProgress] {
        presenter.bodies.compactMap { if case .jobProgress(let progress) = $0 { progress } else { nil } }
    }
}
