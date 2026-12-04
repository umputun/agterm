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
                         controlEventSink: { drafts.kinds.append($0.kind) })
    }

    private func treeChanges(during action: () -> Void) -> Int {
        let before = drafts.kinds.filter { $0 == .treeChanged }.count
        action()
        return drafts.kinds.filter { $0 == .treeChanged }.count - before
    }

    @Test func aRemoteOverlayInvalidatesTheTreeWhenItsSlotIsTakenAndFreed() throws {
        let (session, _) = try origin()
        var opened: RemoteOverlayOpen = .notPresented

        #expect(treeChanges { opened = open(session) } == 1)
        let job = try job(of: opened)
        #expect(treeChanges { jobs.finish(job, .exited(0)) } == 1)
    }

    @Test func aHeldRemoteSlotInvalidatesTheTreeOnlyOnceItIsFreed() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))

        #expect(treeChanges { jobs.finish(job, .exited(0)) } == 0)
        #expect(treeChanges { store.remoteOverlaySurfaceClosed(job, forSession: session.id, from: hub.presenter(of: session.id) ?? -1) } == 1)
    }

    @Test func promotingTheSplitInvalidatesTheTreeForAReservationThatChangesPane() throws {
        let (session, _) = try origin(split: true)
        session.splitSurface = SpySurface()
        _ = try job(of: open(session, pane: .right))

        #expect(treeChanges { store.closePrimaryPane(session.id) } == 1)
        #expect(session.remoteOverlays.slot(.left) != nil)
    }

    @Test func swappingPanesInvalidatesTheTreeForAReservationThatChangesPane() throws {
        let (session, _) = try origin(split: true)
        session.surface = SpySurface()
        session.splitSurface = SpySurface()
        _ = try job(of: open(session, pane: .right))

        #expect(treeChanges { store.swapPanes(session.id) } == 1)
        #expect(session.remoteOverlays.slot(.left) != nil)
    }

    @Test func aRefusedRemoteOverlayLeavesTheTreeAlone() throws {
        let (session, _) = try origin()
        _ = try job(of: open(session))
        var second: RemoteOverlayOpen = .notPresented

        #expect(treeChanges { second = open(session) } == 0)
        #expect(second == .slotTaken)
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

    @Test func anUnclaimedPaneGoesToTheHolder() throws {
        let (session, _) = try origin(split: true)
        let left = try claimant(session, leads: [session.paneIdentity])

        let job = try job(of: open(session, pane: .right))

        #expect(requests(presenter) == [job])
        #expect(requests(left.sink).isEmpty)
    }

    @Test func aResizeAndCloseReachTheOriginalOwnerAfterTheLeadMoves() throws {
        let (session, _) = try origin()
        let first = try claimant(session, leads: [session.paneIdentity])
        _ = try job(of: open(session, size: 50))
        let second = try claimant(session, leads: [session.paneIdentity])

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 70) == true)
        #expect(store.closeRemoteOverlay(session.id, pane: nil))

        #expect(first.sink.bodies.contains { if case .overlayResize = $0 { true } else { false } })
        #expect(first.sink.bodies.contains { if case .overlayClose = $0 { true } else { false } })
        #expect(!second.sink.bodies.contains { if case .overlayResize = $0 { true } else { false } })
        #expect(!second.sink.bodies.contains { if case .overlayClose = $0 { true } else { false } })
    }

    @Test func losingOneViewerTakesBackOnlyTheOverlayItHeld() throws {
        let (session, _) = try origin(split: true)
        let left = try claimant(session, leads: [session.paneIdentity])
        _ = try claimant(session, leads: [try #require(session.splitPaneIdentity)])
        let leftJob = try job(of: open(session, pane: .left))
        let rightJob = try job(of: open(session, pane: .right))

        hub.unsubscribe(left.id)

        #expect(jobs.job(leftJob)?.state == .finished(.canceled))
        #expect(session.remoteOverlays.slot(.left) == nil)
        #expect(session.remoteOverlays.slot(.right)?.job == rightJob)
        guard case .unclaimed? = jobs.job(rightJob)?.state else { Issue.record("the other viewer's job ended"); return }
    }

    @Test func aHeadlessOriginReturnsOnlyTheLostViewersJobToPending() throws {
        let (headless, session) = headlessOrigin()
        let left = try claimant(session, leads: [session.paneIdentity])
        let right = try claimant(session, leads: [try #require(session.splitPaneIdentity)])
        let leftJob = try job(of: headlessOpen(headless, session, pane: .left))
        let rightJob = try job(of: headlessOpen(headless, session, pane: .right))

        hub.unsubscribe(left.id)

        #expect(session.remoteOverlays.slot(.left)?.owner == nil)
        #expect(jobs.job(leftJob)?.state == .unpresented)
        #expect(session.remoteOverlays.slot(.right)?.owner == right.gen)
        guard case .unclaimed? = jobs.job(rightJob)?.state else { Issue.record("the other viewer's job was withdrawn"); return }
    }

    @Test func aViewerThatStallsOnItsOwnOfferLeavesTheJobPending() throws {
        let (headless, session) = headlessOrigin()
        let job = try job(of: headlessOpen(headless, session, pane: .left))
        let stalling = try claimant(session, leads: [session.paneIdentity], kinds: PresentationHub.supportedKinds)
        stalling.sink.stalls = true

        #expect(headless.offerPendingOverlay(try #require(session.remoteOverlays.slot(.left)), in: session))

        #expect(!hub.isConnected(owner: stalling.gen))
        #expect(session.remoteOverlays.slot(.left)?.owner == nil)
        #expect(jobs.job(job)?.state == .unpresented)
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

    private func headlessOrigin() -> (AppStore, Session) {
        let (headless, session) = makeHeadlessSession(split: true)
        headless.presentationHub = hub
        headless.overlayJobs = jobs
        hub.onOwnerLost = { [headless] session, owner in headless.remoteOverlayOwnerLost(forSession: session, owner: owner) }
        return (headless, session)
    }

    private func headlessOpen(_ headless: AppStore, _ session: Session, pane: OverlayPane) -> RemoteOverlayOpen {
        headless.openRemoteOverlay(session.id, options: ControlSessionOverlayOpenOptions(
            command: "revdiff", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil, follow: true, pane: pane),
            context: Self.context)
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

    @Test(arguments: [nil, .unowned, .leader, .follower] as [ZmxLeadRole?], OverlayPane.allCases)
    func aPaneOverlayUsesOnlyItsOwnLead(role: ZmxLeadRole?, pane: OverlayPane) throws {
        let (session, _) = try origin(split: true)
        let right = try #require(session.splitPaneIdentity)
        setLead(pane == .left ? role : .leader, pane: session.paneIdentity)
        setLead(pane == .right ? role : .leader, pane: right)

        let result = open(session, pane: pane)

        if role == .follower {
            _ = try job(of: result)
        } else {
            #expect(result == .notPresented)
            #expect(session.remoteOverlays.slots.isEmpty)
        }
    }

    @Test func overlayRoutingFollowsSwappedPaneIdentities() throws {
        let (session, _) = try origin(split: true)
        realizeSplit(session)
        setLead(.leader, pane: session.paneIdentity)
        #expect(store.swapPanes(session.id) == nil)

        _ = try job(of: open(session, pane: .left))
        #expect(open(session, pane: .right) == .notPresented)
        _ = try job(of: open(session))
    }

    @Test func aRemoteOverlayStillResizesAndClosesAfterTakingTheLeadHere() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))
        setLead(.leader, pane: session.paneIdentity)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 40) == true)
        #expect(presenter.bodies.last == .overlayResize(PresentationOverlayChange(job: job, sizePercent: 40)))
        #expect(store.closeRemoteOverlay(session.id, pane: nil))
        #expect(presenter.bodies.last == .overlayClose(PresentationOverlayChange(job: job)))
        #expect(jobs.job(job)?.state == .finished(.canceled))
    }

    @Test func clearingAPanesOwnedStateClosesItsRemoteOverlayOnly() throws {
        let (session, _) = try origin(split: true)
        let right = try job(of: open(session, pane: .right))
        let left = try job(of: open(session, pane: .left))

        store.clearPaneOwnedState(session.id, pane: .right)

        #expect(presenter.bodies.last == .overlayClose(PresentationOverlayChange(job: right)))
        #expect(jobs.job(right)?.state == .finished(.canceled))
        #expect(jobs.job(left)?.state != .finished(.canceled))
    }

    @Test func losingAPresenterLeavesALocalOverlayAlone() throws {
        let (session, id) = try origin()
        setLead(.leader, pane: session.paneIdentity)
        #expect(open(session) == .notPresented)
        #expect(store.openOverlay(session.id, command: "top"))

        hub.unsubscribe(try #require(id))

        #expect(session.programOverlayActive)
        #expect(session.overlayCommand == "top")
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test(arguments: [true, false])
    func pointSizesReachOnlyAPresenterThatTakesThem(supported: Bool) throws {
        let (session, _) = try origin(kinds: supported ? [PresentationHub.overlayPointsKind] : [])
        let points = OverlayPointSize(width: 640, height: 240)

        let job = try job(of: open(session, size: 60, points: points))

        #expect(presenter.bodies.last == .overlayRequest(PresentationOverlay(
            job: job, pane: nil, sizePercent: 60, points: supported ? points : OverlayPointSize(), backgroundColor: "#102030",
            follow: true, wait: false)))
        #expect(session.remoteOverlays.slot(nil)?.sizePercent == 60)
        #expect(session.remoteOverlays.slot(nil)?.points == points)
    }

    struct PointResize: Sendable, CustomTestStringConvertible {
        let name: String
        let percent: Int?
        let points: OverlayPointSize
        let wantPercent: Int?
        let wantPoints: OverlayPointSize
        var testDescription: String { name }
    }

    nonisolated static let pointResizes = [
        PointResize(name: "points alone merge and keep the percent", percent: nil, points: OverlayPointSize(height: 300),
                    wantPercent: 60, wantPoints: OverlayPointSize(width: 640, height: 300)),
        PointResize(name: "a percent with points replaces them", percent: 40, points: OverlayPointSize(height: 200),
                    wantPercent: 40, wantPoints: OverlayPointSize(height: 200)),
        PointResize(name: "a bare percent clears them", percent: 40, points: OverlayPointSize(),
                    wantPercent: 40, wantPoints: OverlayPointSize()),
        PointResize(name: "full clears them", percent: nil, points: OverlayPointSize(),
                    wantPercent: nil, wantPoints: OverlayPointSize()),
    ]

    @Test(arguments: pointResizes)
    func aResizeIsResolvedAgainstTheSlotAndSentWhole(_ resize: PointResize) throws {
        let (session, _) = try origin(kinds: [PresentationHub.overlayPointsKind])
        let job = try job(of: open(session, size: 60, points: OverlayPointSize(width: 640, height: 240)))

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: resize.percent, points: resize.points) == .sent)

        #expect(session.remoteOverlays.slot(nil)?.sizePercent == resize.wantPercent)
        #expect(session.remoteOverlays.slot(nil)?.points == resize.wantPoints)
        #expect(presenter.bodies.last == .overlayResize(PresentationOverlayChange(
            job: job, sizePercent: resize.wantPercent, points: resize.wantPoints)))
    }

    @Test(arguments: [(RemoteOverlayResize.sent, nil as String?), (.viewerGone, OverlayResultError.viewerGone),
                      (.notFloating, OverlayPointError.notFloating)])
    func aRefusedRemoteResizeNamesItsError(result: RemoteOverlayResize, error: String?) {
        #expect(result.error == error)
    }

    @Test func anOlderPresenterGetsAPointResizeAsItsPercentAlone() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, size: 60, points: OverlayPointSize(width: 640)))

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(height: 300)) == .sent)

        #expect(session.remoteOverlays.slot(nil)?.points == OverlayPointSize(width: 640, height: 300))
        #expect(presenter.bodies.last == .overlayResize(PresentationOverlayChange(job: job, sizePercent: 60)))
    }

    @Test func pointsAloneCannotResizeAFullRemoteOverlay() throws {
        let (session, _) = try origin(kinds: [PresentationHub.overlayPointsKind])
        _ = try job(of: open(session))
        let sent = presenter.frames.count

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(height: 300)) == .notFloating)

        #expect(session.remoteOverlays.slot(nil)?.sizePercent == nil)
        #expect(presenter.frames.count == sent)
    }

    @Test func aPointResizeAfterThePresenterChangedReportsTheViewerGone() throws {
        let (session, id) = try origin(kinds: [PresentationHub.overlayPointsKind])
        let job = try job(of: open(session, size: 60))
        _ = jobs.claim(job) {}
        jobs.started(job)
        hub.unsubscribe(try #require(id))
        _ = try presentAgain(session)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(height: 300)) == .viewerGone)
        #expect(session.remoteOverlays.slot(nil)?.points == OverlayPointSize())
    }

    @Test func aSlotShownOnThePresenterTakesNoPointSizes() throws {
        let (session, _) = try origin()
        _ = try job(of: open(session, size: 60))
        let sent = presenter.frames.count

        #expect(store.resizeOverlayInPoints(session.id, sizePercent: 40, points: OverlayPointSize(height: 240)) == .remote)

        #expect(session.remoteOverlays.slot(nil)?.sizePercent == 60)
        #expect(presenter.frames.count == sent)
    }

    @Test func aSessionWithoutAPresenterOpensItsOverlayHere() throws {
        let (session, _) = try origin(presented: false)

        #expect(open(session) == .notPresented)
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func anOpenReservesTheSlotAsksThePresenterAndCoversNothingHere() throws {
        let (session, _) = try origin()

        let job = try job(of: open(session, size: 60, wait: true))

        #expect(presenter.bodies.last == .overlayRequest(PresentationOverlay(
            job: job, pane: nil, sizePercent: 60, backgroundColor: "#102030", follow: true, wait: true)))
        var expected = RemoteOverlaySlot(job: job, pane: nil, owner: hub.presenter(of: session.id),
                                         sizePercent: 60, wait: true)
        expected.request = PresentationOverlay(job: job, pane: nil, sizePercent: 60, backgroundColor: "#102030",
                                               follow: true, wait: true)
        #expect(session.remoteOverlays.slot(nil) == expected)
        #expect(!session.overlayActive)
        #expect(!session.programOverlayActive)
        #expect(jobs.job(job)?.context == Self.context)
        #expect(jobs.claim(job) {} == Self.context, "a presenter without job.token claims by id")
    }

    @Test func aPaneOverlayNamesTheOriginsPaneIdentity() throws {
        let (session, _) = try origin(split: true)

        let job = try job(of: open(session, pane: .right))

        let pane = try #require(session.splitPaneIdentity)
        #expect(presenter.bodies.last == .overlayRequest(PresentationOverlay(
            job: job, pane: .identity(pane), sizePercent: nil, backgroundColor: "#102030", follow: true, wait: false)))
    }

    @Test func aSecondOpenOnAReservedSlotIsRefused() throws {
        let (session, _) = try origin()
        _ = open(session)

        #expect(open(session) == .slotTaken)
    }

    @Test func aSlotHoldingALocalProgramOverlayIsRefused() throws {
        let (session, _) = try origin()
        store.openOverlay(session.id, command: "top")

        #expect(open(session) == .slotTaken)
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

    @Test func aPaneJobsExitCodeLandsInThatPanesResult() throws {
        let (session, _) = try origin(split: true)
        let job = try job(of: open(session, pane: .right))

        jobs.finish(job, .exited(4))

        #expect(session.paneOverlayExitCode(.right) == 4)
        #expect(session.overlayExitCode == nil)
    }

    @Test(arguments: [(OverlayJobOutcome.canceled, "canceled"), (.launchFailed, "launch-failed"), (.unknown, "unknown")])
    func anOutcomeWithoutAnExitCodeIsRecordedAsTheSlotsFailure(_ outcome: OverlayJobOutcome, _ name: String) throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))

        jobs.finish(job, outcome)

        #expect(session.remoteOverlays.failure(nil) == name)
        #expect(session.overlayExitCode == nil)
    }

    @Test func aLocalOpenClearsARemoteFailure() throws {
        let (session, _) = try origin()
        jobs.finish(try job(of: open(session)), .launchFailed)

        store.openOverlay(session.id, command: "top")

        #expect(session.remoteOverlays.failure(nil) == nil)
    }

    @Test func aRemoteOpenClearsTheSlotsPreviousExitCode() throws {
        let (session, _) = try origin()
        session.overlayExitCode = 9

        _ = open(session)

        #expect(session.overlayExitCode == nil)
    }

    @Test func aWaitJobThatEndsKeepsItsSlotHeldWithItsResultRecorded() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))

        jobs.finish(job, .exited(3))

        #expect(session.remoteOverlays.slot(nil)?.ended == true)
        #expect(session.overlayExitCode == 3)
        #expect(open(session) == .slotTaken)
    }

    @Test func closingAHeldSurfaceFreesItsSlotAndKeepsTheResult() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))
        jobs.finish(job, .exited(3))

        #expect(store.closeRemoteOverlay(session.id, pane: nil))

        #expect(presenter.bodies.last == .overlayClose(PresentationOverlayChange(job: job)))
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(session.overlayExitCode == 3)
    }

    @Test func theViewerClosingAHeldSurfaceFreesItsSlot() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))
        jobs.finish(job, .exited(0))

        store.remoteOverlaySurfaceClosed(job, forSession: session.id, from: hub.presenter(of: session.id) ?? -1)

        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func aSurfaceClosedBeforeItsWaitJobEndsFreesTheSlotAtTheEnd() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))
        _ = jobs.claim(job) {}
        jobs.started(job)

        store.remoteOverlaySurfaceClosed(job, forSession: session.id, from: hub.presenter(of: session.id) ?? -1)
        #expect(session.remoteOverlays.slot(nil)?.job == job)
        jobs.finish(job, .canceled)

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

    @Test(arguments: [OverlayJobOutcome.exited(3), .unknown])
    func losingThePresenterFreesAHeldSurfacesSlotAndKeepsItsOutcome(_ outcome: OverlayJobOutcome) throws {
        let (session, id) = try origin()
        let job = try job(of: open(session, wait: true))
        jobs.finish(job, outcome)

        hub.unsubscribe(try #require(id))

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(jobs.job(job)?.state == .finished(outcome))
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

    @Test func anOldJobEndingLeavesTheNewPresentersJobAlone() throws {
        let (session, id) = try origin(split: true)
        let old = try job(of: open(session, pane: .left))
        _ = jobs.claim(old) {}
        jobs.started(old)
        hub.unsubscribe(try #require(id))
        _ = try presentAgain(session)
        let newer = try job(of: open(session, pane: .right))

        jobs.finish(old, .exited(1))

        #expect(session.remoteOverlays.slots.map(\.job) == [newer])
        #expect(jobs.job(newer)?.state == .unclaimed(deadline: clock.now.addingTimeInterval(OverlayJobs.launchWindow)))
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

    @Test func aRefusalFromThePresenterFailsTheLaunch() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))

        store.rejectRemoteOverlay(job, forSession: session.id, from: hub.presenter(of: session.id) ?? -1)

        #expect(jobs.job(job)?.state == .finished(.launchFailed))
        #expect(session.remoteOverlays.failure(nil) == "launch-failed")
    }

    @Test func closingAnUnclaimedJobCancelsItAndAsksThePresenterToTakeItDown() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))

        #expect(store.closeRemoteOverlay(session.id, pane: nil))

        #expect(presenter.bodies.last == .overlayClose(PresentationOverlayChange(job: job)))
        #expect(jobs.job(job)?.state == .finished(.canceled))
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func closingARunningJobReachesItsHelperAndKeepsTheSlotUntilItReports() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))
        var reached = 0
        _ = jobs.claim(job) { reached += 1 }
        jobs.started(job)

        store.closeRemoteOverlay(session.id, pane: nil)

        #expect(reached == 1)
        #expect(session.remoteOverlays.slot(nil)?.job == job)
    }

    @Test func closingASlotNoViewerHoldsIsRefused() throws {
        let (session, _) = try origin()

        #expect(!store.closeRemoteOverlay(session.id, pane: nil))
    }

    @Test func aResizeIsRecordedAndSentWhileTheJobsStreamIsUp() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 40) == true)

        #expect(session.remoteOverlays.slot(nil)?.sizePercent == 40)
        #expect(presenter.bodies.last == .overlayResize(PresentationOverlayChange(job: job, sizePercent: 40)))
    }

    @Test func aResizeFailsOnceTheJobsStreamIsGoneEvenWithANewerOne() throws {
        let (session, id) = try origin()
        let job = try job(of: open(session))
        _ = jobs.claim(job) {}
        jobs.started(job)
        hub.unsubscribe(try #require(id))
        let newer = Sink()
        let newerID = try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [], mode: .presenter),
                                        sink: newer) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: newer.frames[0].gen, rev: 0, body: .presenterAcquire), from: newerID)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 40) == false)
    }

    @Test func aResizeWithNoRemoteOverlayIsNotTheRemotePaths() throws {
        let (session, _) = try origin()

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 40) == nil)
    }

    @Test func theTreeReportsTheReservedSlotAndNoLocalOverlay() throws {
        let (session, _) = try origin(split: true)
        _ = open(session, size: 50)
        _ = open(session, pane: .right)

        let node = try #require(store.controlTree().workspaces[0].sessions.first { $0.id == session.id.uuidString })

        #expect(node.remoteOverlays == [ControlRemoteOverlayNode(pane: nil, sizePercent: 50),
                                        ControlRemoteOverlayNode(pane: "right", sizePercent: nil)])
        #expect(!node.overlay)
        #expect(node.paneOverlays == nil)
    }

    @Test func theTreeOmitsRemoteOverlaysWhenNoneIsHeld() throws {
        let (session, _) = try origin()

        let node = try #require(store.controlTree().workspaces[0].sessions.first { $0.id == session.id.uuidString })

        #expect(node.remoteOverlays == nil)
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

    @Test func closingTheSourceFreesAHeldSlot() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))
        jobs.finish(job, .exited(3))

        store.closeSession(session.id)

        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func aCommandTooLargeForTheHelperIsRefusedWithoutAJob() throws {
        let (session, _) = try origin()
        store.openHud(session.id, command: "hud.sh", spec: HudSpec(message: "working"), file: "/tmp/hud",
                      size: HudPanelSize(widthPercent: 30, heightPercent: 8))
        let command = String(repeating: "x", count: PresentationCodec.maxFrameBytes / 2)
        let context = OverlayLaunchContext(command: command, cwd: "/tmp", sessionEnvironment: [:])

        let result = store.openRemoteOverlay(session.id, options: ControlSessionOverlayOpenOptions(
            command: command, cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil, follow: false, pane: nil),
                                             context: context)

        #expect(result == .tooLarge)
        #expect(session.hudActive)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(!presenter.bodies.contains { if case .overlayRequest = $0 { true } else { false } })
    }

    @Test func aHeldSurfaceStillResizesAfterItsJobLeftTheTable() throws {
        let (session, _) = try origin()
        let held = try job(of: open(session, size: 60, wait: true))
        jobs.finish(held, .exited(0))
        for _ in 0..<OverlayJobs.finishedRetention {
            jobs.finish(jobs.register(session: UUID(), pane: nil, owner: 1, context: Self.context), .exited(0))
        }

        #expect(jobs.job(held) == nil)
        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 40) == true)
    }

    @Test func aPaneTheOriginDoesNotHaveIsRefusedWithoutAJob() throws {
        let (session, _) = try origin()

        #expect(open(session, pane: .right) == .paneMissing)

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(!presenter.bodies.contains { if case .overlayRequest = $0 { true } else { false } })
    }

    @Test func aRefusedWaitRequestRecordsItsFailureAndFreesTheSlot() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session, wait: true))

        store.rejectRemoteOverlay(job, forSession: session.id, from: hub.presenter(of: session.id) ?? -1)

        #expect(session.remoteOverlays.failure(nil) == "launch-failed")
        #expect(session.remoteOverlays.slots.isEmpty)
        _ = try self.job(of: open(session))
    }

    @Test func aRemoteOpenTakesTheSlotFromAnOriginHud() throws {
        let (session, _) = try origin()
        store.openHud(session.id, command: "hud.sh", spec: HudSpec(message: "working"), file: "/tmp/hud",
                      size: HudPanelSize(widthPercent: 30, heightPercent: 8))

        _ = try job(of: open(session))

        #expect(!session.hudActive)
        #expect(!session.overlayActive)
    }

    private func writeProgress(_ session: Session, _ report: ProgressReport, pane: TerminalZoomSurface = .overlay)
        -> Result<TerminalZoomSurface, ProgressWriteRefusal> {
        store.writeProgress(ControlProgressWrite(report: report, pane: pane), session: session)
    }

    private var jobProgress: [PresentationJobProgress] {
        presenter.bodies.compactMap { if case .jobProgress(let progress) = $0 { progress } else { nil } }
    }

    @Test(arguments: [(nil, .overlay), (.left, .overlayLeft), (.right, .overlayRight)] as [(OverlayPane?, TerminalZoomSurface)])
    func aWriteToAPresentedJobIsQueuedToItsPresenterAndRecordedNowhereHere(pane: OverlayPane?, slot: TerminalZoomSurface) throws {
        let (session, _) = try origin(split: true, kinds: [PresentationHub.jobProgressKind])
        realizeSplit(session)
        let job = try job(of: open(session, pane: pane))
        _ = jobs.claim(job) {}

        #expect(writeProgress(session, .update(PaneProgress(state: .set, percent: 42)), pane: slot) == .success(slot))
        #expect(writeProgress(session, .remove, pane: slot) == .success(slot))

        #expect(jobProgress == [PresentationJobProgress(job: job, state: "set", percent: 42, remaining: ProgressBook.lifetime),
                                PresentationJobProgress(job: job, state: nil, percent: nil, remaining: 0)])
        #expect(store.controlTree().workspaces.flatMap(\.sessions).allSatisfy { $0.progress == nil })
        jobs.finish(job, .canceled)
    }

    @Test func aPresenterThatPredatesTheKindIsToldSo() throws {
        let (session, _) = try origin()
        let job = try job(of: open(session))

        #expect(writeProgress(session, .update(PaneProgress(state: .pause, percent: nil)))
            == .failure(ProgressWriteRefusal(message: "the Mac showing this overlay is too old for this")))
        #expect(jobProgress.isEmpty)
        jobs.finish(job, .canceled)
    }

    @Test func aPresenterWhoseStreamDropsTheFrameIsGone() throws {
        let (session, _) = try origin(kinds: [PresentationHub.jobProgressKind])
        let job = try job(of: open(session))
        _ = jobs.claim(job) {}
        jobs.started(job)
        presenter.stalls = true

        #expect(writeProgress(session, .update(PaneProgress(state: .pause, percent: nil)))
            == .failure(ProgressWriteRefusal(message: OverlayResultError.viewerGone)))
        jobs.finish(job, .canceled)
    }

    @Test func aJobNoHelperClaimedHasNoTerminalYet() throws {
        let (session, _) = try origin(kinds: [PresentationHub.jobProgressKind])
        let job = try job(of: open(session))

        #expect(writeProgress(session, .update(PaneProgress(state: .set, percent: 42)))
            == .failure(ProgressWriteRefusal(message: "no running terminal in overlay")))
        #expect(jobProgress.isEmpty)
        jobs.finish(job, .canceled)
    }

    @Test func aJobHeldForAViewerToComeHasNoPresenter() throws {
        let (headless, session) = headlessOrigin()
        let job = try job(of: headlessOpen(headless, session, pane: .left))

        #expect(headless.writeProgress(ControlProgressWrite(report: .remove, pane: .overlayLeft), session: session)
            == .failure(ProgressWriteRefusal(message: OverlayResultError.viewerGone)))
        jobs.finish(job, .canceled)
    }

    @Test func aJobThatEndedUnderItsHeldSurfaceIsRefusedThoughItsPresenterStays() throws {
        let (session, _) = try origin(kinds: [PresentationHub.jobProgressKind])
        let job = try job(of: open(session, wait: true))
        jobs.finish(job, .exited(0))
        #expect(session.remoteOverlays.slot(nil)?.ended == true)

        #expect(writeProgress(session, .update(PaneProgress(state: .set, percent: 42)))
            == .failure(ProgressWriteRefusal(message: "no running terminal in overlay")))
        #expect(jobProgress.isEmpty)
    }

    private func realizeSplit(_ session: Session) {
        session.surface = SpySurface(paneToken: "primary")
        session.splitSurface = SpySurface(paneToken: "split")
    }

    @Test func aPaneJobFollowsItsPaneAcrossASwap() throws {
        let (session, _) = try origin(split: true)
        realizeSplit(session)
        let job = try job(of: open(session, pane: .right))

        #expect(store.swapPanes(session.id) == nil)
        #expect(session.remoteOverlays.slot(.left)?.job == job)
        #expect(session.remoteOverlays.slot(.right) == nil)
        jobs.finish(job, .canceled)

        #expect(session.remoteOverlays.failure(.left) == "canceled")
        #expect(session.remoteOverlays.failure(.right) == nil)
    }

    @Test func aSwapMovesARecordedRemoteFailureWithItsPane() throws {
        let (session, _) = try origin(split: true)
        realizeSplit(session)
        jobs.finish(try job(of: open(session, pane: .right)), .launchFailed)

        #expect(store.swapPanes(session.id) == nil)

        #expect(session.remoteOverlays.failure(.left) == "launch-failed")
        #expect(session.remoteOverlays.failure(.right) == nil)
    }

    @Test func aPromotedSplitKeepsItsJobOnTheLeftAndThePrimarysJobEnds() throws {
        let (session, _) = try origin(split: true)
        realizeSplit(session)
        let left = try job(of: open(session, pane: .left))
        let right = try job(of: open(session, pane: .right))

        store.closePrimaryPane(session.id)

        #expect(jobs.job(left)?.state == .finished(.canceled))
        #expect(presenter.bodies.contains(.overlayClose(PresentationOverlayChange(job: left))))
        #expect(session.remoteOverlays.slots.map(\.job) == [right])
        #expect(session.remoteOverlays.slot(.left)?.job == right)
    }

    @Test func closingTheSplitEndsItsJobAndALateOutcomeRecordsNothing() throws {
        let (session, _) = try origin(split: true)
        realizeSplit(session)
        let job = try job(of: open(session, pane: .right))
        var reached = 0
        _ = jobs.claim(job) { reached += 1 }
        jobs.started(job)

        store.closeSplit(session.id)

        #expect(reached == 1)
        #expect(session.remoteOverlays.slots.isEmpty)
        jobs.finish(job, .exited(0))
        #expect(session.paneOverlayExitCode(.right) == nil)
    }
}
