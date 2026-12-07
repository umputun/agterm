import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct PaneSessionTests {
    final class Link: RemotePresentationLink {
        var sent: [PresentationFrame.Body] = []
        var stopped = false
        func send(_ line: Data) {
            if let frame = try? PresentationCodec.decode(line.dropLast()) { sent.append(frame.body) }
        }
        func stop() { stopped = true }
    }

    final class Transport: RemotePresentationTransport {
        var links: [Link] = []
        var lines: [@MainActor (Data) -> Void] = []
        var closes: [@MainActor (String) -> Void] = []
        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            lines.append(onLine)
            closes.append(onClose)
            let link = Link()
            links.append(link)
            return link
        }
    }

    final class Attach: PaneAttach {
        let argv: [String]
        let grid: PtyGrid
        let output: @MainActor (Data) -> Void
        let end: @MainActor (AttachEnd) -> Void
        var sent: [Data] = []
        var resizes: [PtyGrid] = []
        var closed = false

        init(argv: [String], grid: PtyGrid, output: @escaping @MainActor (Data) -> Void, end: @escaping @MainActor (AttachEnd) -> Void) {
            self.argv = argv
            self.grid = grid
            self.output = output
            self.end = end
        }

        func send(_ data: Data) { sent.append(data) }
        func resize(_ grid: PtyGrid) { resizes.append(grid) }
        func close() { closed = true }

        private func variable(_ name: String) -> String? {
            let words = argv.joined(separator: " ").split(whereSeparator: { $0 == " " || $0 == "'" })
            return words.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }

        var nonce: String { variable(ZmxLeadAttachment.nonceVariable) ?? "" }
        var claims: Bool { variable(ZmxLeadAttachment.claimVariable) == "1" }
        var reclaim: String? { variable(ZmxLeadAttachment.reclaimVariable) }

        func role(_ role: String, _ generation: Int, nonce: String? = nil) {
            output(Data("\u{1b}]2;zmx-role;\(nonce ?? self.nonce):\(role):\(generation)\u{07}".utf8))
        }

        func print(_ text: String) { output(Data(text.utf8)) }
    }

    @MainActor
    final class Clock {
        private var waiters: [(TimeInterval, CheckedContinuation<Void, Never>)] = []

        func wait(_ duration: TimeInterval) async {
            await withCheckedContinuation { waiters.append((duration, $0)) }
        }

        func fire(_ duration: TimeInterval) {
            let due = waiters.filter { $0.0 == duration }
            waiters.removeAll { $0.0 == duration }
            for waiter in due { waiter.1.resume() }
        }
    }

    /// Hooks holds the harness's environment callbacks, set once the harness exists to capture it.
    @MainActor
    final class Hooks {
        var run: (([String], TimeInterval) async -> (Int32, String))?
        var attach: ((_ argv: [String], _ grid: PtyGrid, _ output: @escaping @MainActor (Data) -> Void,
                      _ end: @escaping @MainActor (AttachEnd) -> Void) -> PaneAttach)?
        var lookup: (() async -> CatalogLookup)?
        var connected: (() -> Bool)?
        var shows: ((UUID?, @escaping @MainActor (Bool) -> Void) -> Void)?
    }

    @MainActor
    final class Harness {
        let transport = Transport()
        let clock = Clock()
        var attaches: [Attach] = []
        var runs: [[String]] = []
        var leadsAtRun: [[UUID]] = []
        var runAnswer: (Int32, String)? = (0, #"{"ok":true}"#)
        var pendingRun: Once<Bool>?
        var runDeadlines: [TimeInterval] = []
        var cancelledRuns = 0
        var shown: [UUID?] = []
        /// holdPresence keeps the host's acknowledgement of the shown pane back until `acknowledge` runs.
        var holdPresence = false
        var acknowledge: ((Bool) -> Void)?
        var lookup = CatalogLookup.unknown
        var heldLookup: Once<CatalogLookup>?
        var holdLookups = false
        var lookups = 0
        var connected = true
        let session: CatalogSession
        let pane: PaneSession

        init(kind: agterm.Host.Kind = .mac, panes: Int = 1, asking: Int? = nil, held: Set<Int> = [], showing: Int? = nil) {
            let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
            let items = (0..<panes).map { index in
                CatalogPane(identity: UUID(), daemon: ZmxSupport.daemonName(for: UUID()), endpoint: endpoint,
                            held: held.contains(index) ? true : nil)
            }
            let status = asking.map { CatalogStatus(state: .blocked, pane: .identity(items[$0].identity)) }
            session = CatalogSession(fields: CatalogSessionFields(
                id: UUID(), name: "ci flakes", parent: nil, cwd: "/tmp", primary: items[0].identity, axis: panes > 1 ? "vertical" : nil,
                shown: true, lifecycle: .live, status: status), panes: items)
            let hooks = Hooks()
            let clock = clock
            var environment = PaneEnvironment(
                attach: { hooks.attach!($0, $1, $2, $3) },
                transport: transport,
                run: { await hooks.run!($0, $1) },
                lookup: { _ in await hooks.lookup!() },
                connected: { hooks.connected!() },
                sleep: { await clock.wait($0) })
            environment.shows = { hooks.shows?($0, $1) }
            pane = PaneSession(session: session, window: nil, host: .init(name: "studio", address: "studio", kind: kind),
                               environment: environment, showing: showing.map { items[$0].identity })
            hooks.attach = { [weak self] argv, grid, output, end in
                let made = Attach(argv: argv, grid: grid, output: output, end: end)
                self?.attaches.append(made)
                return made
            }
            hooks.run = { [weak self] argv, deadline in
                guard let self else { return (1, "") }
                runs.append(argv)
                runDeadlines.append(deadline)
                leadsAtRun.append(leads.last ?? [])
                if let runAnswer { return runAnswer }
                let once = Once<Bool>()
                pendingRun = once
                let answer = await withTaskCancellationHandler { await once.wait() } onCancel: { Task { @MainActor in once.fire(nil) } }
                if Task.isCancelled { cancelledRuns += 1 }
                return answer == true ? (0, #"{"ok":true}"#) : (1, "")
            }
            hooks.lookup = { [weak self] in
                guard let self else { return .unknown }
                lookups += 1
                guard holdLookups else { return lookup }
                let once = Once<CatalogLookup>()
                heldLookup = once
                return await once.wait() ?? .unknown
            }
            hooks.connected = { [weak self] in self?.connected ?? false }
            hooks.shows = { [weak self] pane, acknowledged in
                guard let self else { return }
                shown.append(pane)
                if holdPresence { acknowledge = acknowledged } else { acknowledged(true) }
            }
        }

        var link: Link { transport.links.last! }
        var attach: Attach { attaches.last! }

        var leads: [[UUID]] {
            transport.links.flatMap(\.sent).compactMap {
                if case .leadReport(let report) = $0 { return report.leaders }
                return nil
            }
        }

        var clears: [PresentationClearReason] {
            transport.links.flatMap(\.sent).compactMap {
                if case .statusClear(let clear) = $0 { return clear.reason }
                return nil
            }
        }

        var rejected: [PresentationAskRef] {
            transport.links.flatMap(\.sent).compactMap {
                if case .askRejected(let ref) = $0 { return ref }
                return nil
            }
        }

        var resolved: [PresentationAskAnswer] {
            transport.links.flatMap(\.sent).compactMap {
                if case .askResolve(let answer) = $0 { return answer }
                return nil
            }
        }

        private var rev = 1

        func next(_ body: PresentationFrame.Body) {
            rev += 1
            deliver(body, rev: rev)
        }

        func offer(_ form: AskForm? = nil, id: String = "a1", pane: PresentationPane? = nil, remaining: Double? = nil,
                   offer: Int? = 3) {
            next(.askRequest(AskFixture.request(form, id: id, pane: pane, remaining: remaining, offer: offer)))
        }

        func typing() async {
            await live()
            clock.fire(PaneSession.quiet)
            await settle()
        }

        func connect(asksOnly: Bool = true) {
            var kinds = ["status", PresentationHub.leadReportKind, PresentationHub.statusClearKind]
            if asksOnly { kinds.append(PresentationHub.asksOnlyKind) }
            deliver(.hello(PresentationHello(version: 1, kinds: kinds, mode: .mirror)), rev: 0)
            deliver(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        }

        func deliver(_ body: PresentationFrame.Body, rev: Int) {
            let line = (try? PresentationCodec.encode(PresentationFrame(gen: 7, rev: rev, body: body)).dropLast()) ?? Data()
            transport.lines.last?(Data(line))
        }

        func live() async {
            pane.open()
            pane.grid(cols: 60, rows: 20)
            connect()
            attach.role("leader", 1)
            attach.print("$ ")
            await settle()
        }
    }

    private var identity: (Harness) -> UUID { { $0.pane.pane.identity } }

    @Test func nothingAttachesBeforeTheHostAgreesAsksOnly() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        #expect(harness.attaches.isEmpty)

        harness.connect(asksOnly: false)
        await settle()

        #expect(harness.attaches.isEmpty)
        #expect(harness.pane.phase == .needsUpdate)
    }

    @Test func theFirstAttachClaimsAtTheMeasuredGridAndAResizeFollowsOnTheSameAttach() async {
        let harness = Harness()
        harness.pane.open()
        harness.connect()
        #expect(harness.attaches.isEmpty)

        harness.pane.grid(cols: 60, rows: 20)
        harness.pane.grid(cols: 60, rows: 20)
        harness.pane.grid(cols: 50, rows: 30)

        #expect(harness.attaches.count == 1)
        #expect(harness.attach.grid == PtyGrid(cols: 60, rows: 20))
        #expect(harness.attach.claims)
        #expect(harness.attach.reclaim == nil)
        #expect(harness.attach.resizes == [PtyGrid(cols: 50, rows: 30)])
    }

    @Test func inputOpensOnOutputAfterTheLeaderReportAndNothingTypedBeforeIsSent() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.pane.screen.input.insert("early")
        harness.attach.role("leader", 1)

        #expect(!harness.pane.inputOpen)
        #expect(harness.pane.phase == .live)
        #expect(harness.leads.last == [identity(harness)])

        harness.attach.print("$ ")
        harness.pane.screen.input.insert("ls\n")

        #expect(harness.pane.inputOpen)
        #expect(harness.attach.sent == [Data("ls".utf8), Data([0x0D])])
        #expect(harness.clears == [.select, .key, .submit])
    }

    @Test func aQuietPaneOpensInputHalfASecondAfterTheLeaderReport() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.role("leader", 1)
        await settle()
        #expect(!harness.pane.inputOpen)

        harness.clock.fire(PaneSession.quiet)
        await settle()

        #expect(harness.pane.inputOpen)
    }

    @Test func theTitleSplitAcrossReadsStillReportsTheRole() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        let title = "\u{1b}]2;zmx-role;\(harness.attach.nonce):leader:1\u{07}"
        let bytes = Array(title.utf8)
        harness.attach.output(Data(bytes[..<9]))
        #expect(harness.pane.phase == .opening)

        harness.attach.output(Data(bytes[9...]))

        #expect(harness.pane.phase == .live)
    }

    @Test func aCharacterSplitAcrossReadsIsDrawnWhole() async {
        let harness = Harness()
        await harness.live()
        let bytes = Array("é界".utf8)

        for byte in bytes { harness.attach.output(Data([byte])) }

        let row = harness.pane.screen.terminal.frame().cells[0].map(\.text).joined()
        #expect(row.hasPrefix("$ é界"))
    }

    @Test func theSameRoleAtAHigherGenerationWithdrawsAndReportsTheLeadAgain() async {
        let harness = Harness()
        await harness.live()
        let id = identity(harness)

        harness.attach.role("leader", 3)

        #expect(harness.leads == [[], [id], [], [id]])
        #expect(harness.pane.phase == .live)
    }

    @Test func aRepeatAnOlderGenerationAndAForeignNonceChangeNothing() async {
        let harness = Harness()
        await harness.live()
        let before = harness.leads

        harness.attach.role("leader", 1)
        harness.attach.role("follower", 0)
        harness.attach.role("follower", 9, nonce: "other")

        #expect(harness.leads == before)
        #expect(harness.pane.phase == .live)
        #expect(harness.pane.inputOpen)
    }

    @Test func rolesCoalescedInOneReadAreAppliedInOrder() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        let nonce = harness.attach.nonce

        harness.attach.print("\u{1b}]2;zmx-role;\(nonce):follower:1\u{07}\u{1b}]2;zmx-role;\(nonce):leader:2\u{07}")

        #expect(harness.pane.phase == .live)
        #expect(harness.leads == [[], [identity(harness)]])
    }

    @Test func aFirstFollowerReportShowsTakenBackUntilTakeBackClaimsAgain() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.role("follower", 1)

        #expect(harness.pane.phase == .takenBack)
        harness.pane.screen.input.insert("x")
        #expect(harness.attach.sent.isEmpty)

        harness.pane.takeBack()

        #expect(harness.attaches.count == 2)
        #expect(harness.attaches[0].closed)
        #expect(harness.attach.claims)
        harness.attach.role("leader", 2)
        #expect(harness.pane.phase == .live)
    }

    @Test func aMacTakingThePaneClosesInputAndWithdrawsTheLead() async {
        let harness = Harness()
        await harness.live()

        harness.attach.role("follower", 2)

        #expect(harness.pane.phase == .takenBack)
        #expect(!harness.pane.inputOpen)
        #expect(harness.leads.last == [])
    }

    @Test func closeOnAMacWithdrawsThenAsksTheMacToTakeThePaneByItsIdentity() async {
        let harness = Harness()
        await harness.live()
        let id = identity(harness)

        let closing = Task { await harness.pane.close() }
        await settle()
        #expect(harness.runs.count == 1)
        #expect(harness.leadsAtRun == [[]])
        let line = harness.runs[0].joined(separator: " ")
        #expect(line.contains("--pane-id=\(id.uuidString)"))
        #expect(line.contains("--target=\(harness.session.id.uuidString)"))
        #expect(!harness.pane.inputOpen)
        #expect(!harness.attach.closed)

        harness.attach.role("follower", 2)
        await closing.value

        #expect(harness.attach.closed)
        #expect(harness.link.stopped)
        #expect(harness.pane.phase == .closed)
    }

    @Test func aKeyEventHeldThroughAHandBackReachesNothing() async {
        let harness = Harness()
        await harness.typing()
        let held = harness.pane.screen.input.send

        let closing = Task { await harness.pane.close() }
        await settle()
        held?(Data("z".utf8))
        harness.attach.role("follower", 2)
        await closing.value

        #expect(harness.attach.sent.isEmpty)
    }

    @Test func closeEndsWithinTheHandBackDeadlineWhenTheMacNeverAnswers() async {
        let harness = Harness()
        harness.runAnswer = nil
        await harness.live()

        let closing = Task { await harness.pane.close() }
        await settle()
        #expect(!harness.attach.closed)

        harness.clock.fire(PaneSession.handBack)
        await closing.value

        #expect(harness.attach.closed)
        #expect(harness.pane.phase == .closed)
    }

    @Test func aHandBackStillWaitingWhenTheLeaveEndsIsCancelledAndBoundedByTheLeave() async {
        let harness = Harness()
        harness.runAnswer = nil
        await harness.live()

        let closing = Task { await harness.pane.close() }
        await settle()
        harness.clock.fire(PaneSession.handBack)
        await closing.value
        await settle()

        #expect(harness.runDeadlines == [PaneSession.handBack])
        #expect(harness.cancelledRuns == 1)
    }

    @Test func anUnownedReportDuringALeaveIsNoHandBack() async {
        let harness = Harness()
        harness.runAnswer = nil
        await harness.live()

        let closing = Task { await harness.pane.close() }
        await settle()
        harness.attach.role("unowned", 2)
        await settle()
        #expect(!harness.attach.closed)

        harness.attach.role("follower", 3)
        await closing.value
        #expect(harness.attach.closed)
    }

    @Test func aCloseDuringASplitSwitchOpensNothing() async {
        let harness = Harness(panes: 2)
        harness.runAnswer = nil
        await harness.live()

        let switching = Task { await harness.pane.switchPane(to: harness.session.panes[1].identity) }
        await settle()
        let closing = Task { await harness.pane.close() }
        await settle()
        harness.clock.fire(PaneSession.handBack)
        await switching.value
        await closing.value

        #expect(harness.pane.phase == .closed)
        #expect(harness.transport.links.count == 1)
        harness.pane.open()
        #expect(harness.transport.links.count == 1)
    }

    @Test func aBackgroundLeaveDuringASplitSwitchOpensNothingAndResumesTheShownSplit() async {
        let harness = Harness(panes: 2)
        harness.runAnswer = nil
        await harness.live()
        let first = harness.session.panes[0].identity

        let switching = Task { await harness.pane.switchPane(to: harness.session.panes[1].identity) }
        await settle()
        let leaving = Task { await harness.pane.leaveForBackground() }
        await settle()
        harness.clock.fire(PaneSession.handBack)
        await switching.value
        await leaving.value

        #expect(harness.transport.links.count == 1)
        #expect(harness.shown.last == .some(nil))
        await harness.pane.resume()
        #expect(harness.transport.links.count == 2)
        #expect(harness.pane.pane.identity == first)
    }

    @Test func aResumeStartsNothingOnAPaneNoBackgroundLeaveStopped() async {
        let harness = Harness()

        await harness.pane.resume()
        #expect(harness.transport.links.isEmpty)

        await harness.live()
        #expect(harness.attach.claims)
    }

    @Test func aResumeWithNoBackgroundLeaveDuringASplitSwitchLeavesTheOpenToTheSwitch() async {
        let harness = Harness(panes: 2)
        harness.runAnswer = nil
        await harness.live()
        let next = harness.session.panes[1]

        let switching = Task { await harness.pane.switchPane(to: next.identity) }
        await settle()
        let resuming = Task { await harness.pane.resume() }
        await settle()
        harness.clock.fire(PaneSession.handBack)
        await switching.value
        await resuming.value
        harness.connect()

        #expect(harness.pane.pane.identity == next.identity)
        #expect(harness.attach.argv.joined(separator: " ").contains(next.daemon))
        #expect(harness.attach.claims)
    }

    @Test func aBackgroundLeaveWhileAResumeWaitsForTheLastLeaveStartsNothing() async {
        let harness = Harness()
        harness.runAnswer = nil
        await harness.live()

        let leaving = Task { await harness.pane.leaveForBackground() }
        await settle()
        let resuming = Task { await harness.pane.resume() }
        await settle()
        let again = Task { await harness.pane.leaveForBackground() }
        await settle()
        harness.clock.fire(PaneSession.handBack)
        await leaving.value
        await resuming.value
        await again.value

        #expect(harness.transport.links.count == 1)
        #expect(harness.shown.last == .some(nil))
    }

    @Test func aNewAgreementWhileAnExitWaitsForTheCatalogAttachesNothing() async {
        let harness = Harness()
        await harness.live()
        harness.holdLookups = true

        harness.attach.end(.exit(0))
        await settle()
        harness.connect()
        harness.pane.grid(cols: 40, rows: 10)
        #expect(harness.attaches.count == 1)

        harness.heldLookup?.fire(.missing)
        await settle()

        #expect(harness.pane.phase == .gone)
        #expect(harness.attaches.count == 1)
    }

    @Test func aFirstOpenLostBeforeAnyRoleStillFailsAtTheDeadline() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.end(.lost("reset"))
        await settle()
        #expect(harness.pane.phase == .reconnecting)

        harness.clock.fire(PaneSession.openDeadline)
        await settle()

        #expect(harness.pane.phase == .failed("studio did not open ci flakes in time."))
    }

    @Test func aRetryIsBoundedByItsOwnDeadline() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.end(.refused("no pty"))
        await settle()
        harness.clock.fire(PaneSession.openDeadline)
        harness.pane.retry()
        await settle()

        harness.clock.fire(PaneSession.openDeadline)
        await settle()

        #expect(harness.attach.closed)
        #expect(harness.pane.phase == .failed("studio did not open ci flakes in time."))
    }

    @Test func retryAfterARefusedReconnectClaimsAfresh() async {
        let harness = Harness()
        await harness.live()
        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        #expect(harness.attach.reclaim != nil)

        harness.attach.end(.refused("no pty"))
        harness.pane.retry()

        #expect(harness.attach.claims)
        #expect(harness.attach.reclaim == nil)
    }

    @Test func aResumeWaitingOnTheSameLeaveAsCloseStartsNothing() async {
        let harness = Harness()
        harness.runAnswer = nil
        await harness.live()

        let closing = Task { await harness.pane.close() }
        await settle()
        let resuming = Task { await harness.pane.resume() }
        await settle()
        harness.clock.fire(PaneSession.handBack)
        await closing.value
        await resuming.value

        #expect(harness.pane.phase == .closed)
        #expect(harness.transport.links.count == 1)
    }

    @Test func aRefusedHandBackEndsTheLeaveAtOnce() async {
        let harness = Harness()
        harness.runAnswer = (1, "")
        await harness.live()

        await harness.pane.close()

        #expect(harness.attach.closed)
    }

    @Test func closeOnAServerOrWithoutTheLeadAsksNoMac() async {
        let server = Harness(kind: .server)
        await server.live()
        await server.pane.close()
        #expect(server.runs.isEmpty)
        #expect(server.attach.closed)

        let follower = Harness()
        follower.pane.open()
        follower.pane.grid(cols: 60, rows: 20)
        follower.connect()
        follower.attach.role("follower", 1)
        await follower.pane.close()
        #expect(follower.runs.isEmpty)
    }

    @Test func anAttachTakenOnTheAlternateScreenIsRepairedOnceWithoutAClaim() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        let first = harness.attach
        first.role("leader", 1)
        first.print("\u{1b}[?1049hclaude")
        #expect(harness.pane.inputOpen)

        first.print("\u{1b}[?1049l")

        #expect(first.closed)
        #expect(harness.attaches.count == 2)
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == first.nonce)
        harness.attach.role("leader", 2)
        harness.attach.print("\u{1b}[?1049h\u{1b}[?1049l")
        #expect(harness.attaches.count == 2)
    }

    @Test func aTakeoverBeforeTheAlternateScreenEndsIsNotRepaired() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.role("leader", 1)
        harness.attach.print("\u{1b}[?1049hclaude")
        harness.attach.role("follower", 2)

        harness.attach.print("\u{1b}[?1049l")

        #expect(harness.attaches.count == 1)
        #expect(harness.pane.phase == .takenBack)
    }

    @Test func aTakeoverBetweenTheRepairAndItsReportShowsTakenBack() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.role("leader", 1)
        harness.attach.print("\u{1b}[?1049hclaude")
        harness.attach.print("\u{1b}[?1049l")

        harness.attach.role("follower", 2)

        #expect(harness.attaches.count == 2)
        #expect(harness.pane.phase == .takenBack)
    }

    @Test func anAttachLostUnderALiveStreamReattachesWithoutAClaimAndReplaysNothing() async {
        let harness = Harness()
        await harness.live()
        let first = harness.attach

        first.end(.lost("reset"))
        harness.pane.screen.input.insert("typed while away")
        #expect(harness.pane.phase == .reconnecting)
        await settle()
        #expect(harness.attaches.count == 1)

        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()

        #expect(harness.attaches.count == 2)
        #expect(harness.transport.links.count == 1)
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == first.nonce)
        harness.attach.role("leader", 2)
        harness.attach.print("$ ")
        #expect(harness.attach.sent.isEmpty)
        #expect(harness.pane.inputOpen)
    }

    @Test func anAttachLostWithTheConnectionWaitsForTheNextAgreement() async {
        let harness = Harness()
        await harness.live()
        harness.connected = false

        harness.attach.end(.lost("network"))
        harness.transport.closes.last?("network")
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()

        #expect(harness.attaches.count == 1)
        #expect(harness.pane.phase == .reconnecting)
    }

    @Test func aSwitchToAPaneTheMacClosedReturnsToItsRunningSiblingWithoutClaimingIt() async {
        let harness = Harness(panes: 2)
        await harness.live()
        let first = harness.attach
        let shown = harness.session.panes[0]
        let switching = Task { await harness.pane.switchPane(to: harness.session.panes[1].identity) }
        await settle()
        first.role("follower", 2)
        await switching.value
        harness.connect()
        #expect(harness.attaches.count == 2)
        var row = harness.session
        row.panes.removeLast()
        harness.pane.catalog(row)
        harness.lookup = .found(row)

        harness.attach.end(.exit(1))
        await settle()

        #expect(harness.pane.pane.identity == shown.identity)
        #expect(harness.attaches.count == 3)
        #expect(harness.attach.argv.joined(separator: " ").contains(shown.daemon))
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == nil)
        harness.attach.role("follower", 3)
        #expect(harness.pane.phase == .takenBack)
    }

    @Test func aShownPaneReplacedByAPaneItNeverListedEndsTheSession() async {
        let harness = Harness()
        await harness.live()
        var row = harness.session
        row.panes[0].identity = UUID()
        harness.pane.catalog(row)
        harness.lookup = .found(row)

        harness.attach.end(.exit(1))
        await settle()

        #expect(harness.pane.phase == .gone)
        #expect(harness.attaches.count == 1)
    }

    @Test(arguments: [ExitCase.sameDaemon, .otherDaemon, .held, .ended, .missing, .unknown])
    func anExitIsJudgedByAFreshCatalog(_ exit: ExitCase) async {
        let harness = Harness()
        await harness.live()
        var row = harness.session
        switch exit {
        case .sameDaemon: harness.lookup = .found(row)
        case .otherDaemon:
            row.panes[0].daemon = ZmxSupport.daemonName(for: UUID())
            harness.lookup = .found(row)
        case .held:
            row.panes[0].held = true
            harness.lookup = .found(row)
        case .ended:
            row.fields.lifecycle = .ended
            harness.lookup = .found(row)
        case .missing: harness.lookup = .missing
        case .unknown: harness.lookup = .unknown
        }

        harness.attach.end(.exit(0))
        await settle()

        #expect(harness.lookups == 1)
        #expect(harness.pane.phase == exit.phase)
        #expect(harness.attaches.count == (exit == .sameDaemon ? 2 : 1))
    }

    enum ExitCase: CaseIterable, Sendable {
        case sameDaemon, otherDaemon, held, ended, missing, unknown

        var phase: PaneSession.Phase {
            switch self {
            case .sameDaemon: .reconnecting
            case .unknown: .unknown
            default: .gone
            }
        }
    }

    @Test func aTakenBackPaneWhoseAttachDropsReattachesWithoutAClaim() async {
        let harness = Harness()
        await harness.live()
        harness.attach.role("follower", 2)

        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()

        #expect(harness.attaches.count == 2)
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == nil)
        harness.attach.role("follower", 3)
        #expect(harness.pane.phase == .takenBack)
    }

    @Test func aTakenBackPaneWhoseAttachExitsReattachesWithoutAClaim() async {
        let harness = Harness()
        await harness.live()
        harness.attach.role("follower", 2)
        harness.lookup = .found(harness.session)

        harness.attach.end(.exit(0))
        await settle()

        #expect(harness.attaches.count == 2)
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == nil)
    }

    @Test func aReturnToTheFrontReclaimsWithTheAttachThatLedAndClaimsNothing() async {
        let harness = Harness(kind: .server)
        await harness.live()
        let first = harness.attach
        await harness.pane.leaveForBackground()

        await harness.pane.resume()

        #expect(harness.pane.phase == .reconnecting)
        #expect(harness.transport.links.count == 2)
        harness.connect()
        #expect(harness.attaches.count == 2)
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == first.nonce)
    }

    @Test func takenBackSurvivesAReturnToTheFrontUntilTakeBack() async {
        let harness = Harness()
        await harness.live()
        harness.attach.role("follower", 2)
        await harness.pane.leaveForBackground()

        await harness.pane.resume()
        harness.connect()

        #expect(harness.pane.phase == .takenBack)
        #expect(harness.attaches.count == 1)
        harness.pane.takeBack()
        #expect(harness.attaches.count == 2)
        #expect(harness.attach.claims)
    }

    @Test func anOpenDeadlineBelongsToItsOwnOpen() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.role("leader", 1)
        harness.attach.role("follower", 2)
        harness.pane.takeBack()
        harness.attach.role("leader", 3)
        await settle()

        harness.clock.fire(PaneSession.openDeadline)
        await settle()

        #expect(harness.pane.phase == .live)
    }

    @Test func aTakeBackTheHostNeverAnswersFailsAtItsDeadline() async {
        let harness = Harness()
        await harness.live()
        harness.attach.role("follower", 2)
        harness.pane.takeBack()
        await settle()

        harness.clock.fire(PaneSession.openDeadline)
        await settle()

        #expect(harness.attach.closed)
        #expect(harness.pane.phase == .failed("studio did not give ci flakes back in time."))
    }

    @Test func nothingAttachesWhileALeaveWaitsForTheMac() async {
        let harness = Harness()
        harness.runAnswer = nil
        await harness.live()

        let closing = Task { await harness.pane.close() }
        await settle()
        harness.connect()
        harness.pane.grid(cols: 40, rows: 10)
        harness.attach.role("leader", 3)
        #expect(harness.leads.last == [])
        harness.attach.end(.lost("reset"))
        await closing.value
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()

        #expect(harness.attaches.count == 1)
        #expect(harness.pane.phase == .closed)
    }

    @Test func aNewStatusIsClearedByTypingAgain() async {
        let harness = Harness()
        await harness.live()
        harness.pane.screen.input.insert("a")
        harness.pane.screen.input.insert("b")
        #expect(harness.clears == [.select, .key])

        let blocked = PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil,
                                         pane: .identity(identity(harness)), changedAt: nil)
        harness.deliver(.status(blocked), rev: 2)
        harness.pane.screen.input.insert("c")

        #expect(harness.clears == [.select, .key, .key])
        #expect(harness.pane.asking == identity(harness))
    }

    @Test func aRefusedPtyFailsWithTheReasonAndRetryAttachesAgain() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()

        harness.attach.end(.refused("no pty"))
        #expect(harness.pane.phase == .failed("no pty"))

        harness.pane.retry()
        #expect(harness.attaches.count == 2)
    }

    @Test func aPaneNamedByTheCallerWinsOverThePaneTheStatusCameFrom() {
        let harness = Harness(panes: 2, asking: 0, showing: 1)
        #expect(harness.pane.pane.identity == harness.session.panes[1].identity)
    }

    @Test func aBlockedSplitSessionOpensOnThePaneThatAsks() {
        let harness = Harness(panes: 2, asking: 1)
        #expect(harness.pane.pane.identity == harness.session.panes[1].identity)
    }

    @Test func aSplitSwitchHandsTheShownPaneBackBeforeOpeningTheOther() async {
        let harness = Harness(panes: 2)
        await harness.live()
        let first = harness.attach
        let other = harness.session.panes[1].identity

        let switching = Task { await harness.pane.switchPane(to: other) }
        await settle()
        #expect(harness.runs.count == 1)
        #expect(harness.transport.links.count == 1)

        first.role("follower", 2)
        await switching.value

        #expect(first.closed)
        #expect(harness.transport.links.count == 2)
        #expect(harness.pane.pane.identity == other)
        harness.connect()
        #expect(harness.attaches.count == 2)
    }

    @Test func theHostIsToldWhichPaneIsShownThroughASwitchAndClose() async {
        let harness = Harness(panes: 2)
        await harness.live()
        let first = harness.session.panes[0].identity
        let other = harness.session.panes[1].identity
        #expect(harness.shown == [first])

        let switching = Task { await harness.pane.switchPane(to: other) }
        await settle()
        harness.attach.role("follower", 2)
        await switching.value
        #expect(harness.shown == [first, nil, other])

        harness.connect()
        harness.attach.role("leader", 3)
        let closing = Task { await harness.pane.close() }
        await settle()
        harness.attach.role("follower", 4)
        await closing.value
        #expect(harness.shown == [first, nil, other, nil])
    }

    @Test func typingWaitsForTheHostToKnowThePaneIsShown() async {
        let harness = Harness()
        harness.holdPresence = true
        await harness.live()
        #expect(harness.pane.phase == .live)
        #expect(!harness.pane.inputOpen)

        harness.acknowledge?(true)
        #expect(harness.pane.inputOpen)

        harness.acknowledge?(false)
        #expect(!harness.pane.inputOpen)
    }

    @Test func leavingStopsPresenceAndResumingAsksForItAgainBeforeTyping() async {
        let harness = Harness(kind: .server)
        harness.holdPresence = true
        await harness.live()
        harness.acknowledge?(true)
        #expect(harness.pane.inputOpen)

        let stale = harness.acknowledge
        await harness.pane.leaveForBackground()
        #expect(harness.shown.last == .some(nil))
        #expect(!harness.pane.inputOpen)

        await harness.pane.resume()
        #expect(harness.shown.last == harness.pane.pane.identity)
        stale?(true)
        #expect(!harness.pane.inputOpen)
    }

    @Test func aSwitchTargetThatStopsDuringTheHandBackKeepsTheShownPaneWithoutClaimingIt() async {
        let harness = Harness(panes: 2)
        await harness.live()
        let first = harness.attach
        let shown = harness.session.panes[0]

        let switching = Task { await harness.pane.switchPane(to: harness.session.panes[1].identity) }
        await settle()
        var stopped = harness.session
        stopped.panes[1].held = true
        harness.pane.catalog(stopped)
        first.role("follower", 2)
        await switching.value

        #expect(harness.pane.pane.identity == shown.identity)
        harness.connect()
        #expect(harness.attaches.count == 2)
        #expect(harness.attach.argv.joined(separator: " ").contains(shown.daemon))
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == nil)

        harness.attach.role("follower", 3)

        #expect(harness.pane.phase == .takenBack)
    }

    @Test func aSwitchWhoseTargetAndShownPaneBothStopDuringTheHandBackShowsTheSessionGone() async {
        let harness = Harness(panes: 2)
        await harness.live()
        let first = harness.attach

        let switching = Task { await harness.pane.switchPane(to: harness.session.panes[1].identity) }
        await settle()
        var stopped = harness.session
        stopped.panes[0].held = true
        stopped.panes[1].held = true
        harness.pane.catalog(stopped)
        first.role("follower", 2)
        await switching.value

        #expect(harness.pane.phase == .gone)
        #expect(harness.transport.links.count == 1)
    }

    @Test func aFirstOpenThatNeverGoesLiveFailsAtTheDeadline() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()

        harness.clock.fire(PaneSession.openDeadline)
        await settle()

        #expect(harness.attach.closed)
        #expect(harness.pane.phase == .failed("studio did not open ci flakes in time."))
        #expect(!harness.pane.reachedLive)
    }

    @Test func anAskForTheLeadPaneCoversItAndStopsTypingButNotTheTerminalsReplies() async {
        let harness = Harness()
        await harness.typing()

        harness.offer(AskFixture.radio, pane: .identity(identity(harness)))
        harness.pane.screen.input.insert("x")

        #expect(harness.pane.ask?.request.id == "a1")
        #expect(!harness.pane.inputOpen)
        #expect(harness.pane.screen.replies != nil)
        #expect(harness.attach.sent.isEmpty)
        #expect(harness.rejected.isEmpty)
    }

    @Test func aKeyEventHeldFromBeforeTheCardReachesNothingUnderIt() async {
        let harness = Harness()
        await harness.typing()
        let held = harness.pane.screen.input.send

        harness.offer()
        held?(Data("y".utf8))

        #expect(harness.attach.sent.isEmpty)
    }

    @Test func anAskForAnotherPaneOrBeforeThePhoneLeadsGoesBack() async {
        let split = Harness(panes: 2)
        await split.live()
        let early = Harness()
        early.pane.open()
        early.pane.grid(cols: 60, rows: 20)
        early.connect()

        split.offer(pane: .identity(split.session.panes[1].identity))
        early.offer()

        #expect(split.pane.ask == nil)
        #expect(split.rejected == [PresentationAskRef(id: "a1", owner: 2, offer: 3)])
        #expect(early.pane.ask == nil)
        #expect(early.rejected == [PresentationAskRef(id: "a1", owner: 2, offer: 3)])
    }

    @Test func anAnswerGoesOutOnceAndTheCardStaysUntilTheHostsOfferlessDismissal() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()
        let card = harness.pane.ask!

        harness.pane.answer(card, buttonAt: 1)
        harness.pane.answer(card, buttonAt: 1)

        #expect(harness.resolved == [PresentationAskAnswer(id: "a1", owner: 2, button: "send", offer: 3)])
        #expect(harness.pane.ask === card)
        #expect(card.sent)

        harness.next(.askDismiss(PresentationAskRef(id: "a1", owner: 2)))

        #expect(harness.pane.ask == nil)
        #expect(harness.pane.inputOpen)
    }

    @Test func aTapOnACardTheHostOfferedAgainSendsNothingAndTheNewOneStartsClean() async {
        let harness = Harness()
        await harness.typing()
        harness.offer(AskFixture.line)
        let old = harness.pane.ask!
        old.draft.text = "draft"

        harness.offer(AskFixture.line, offer: 4)
        harness.pane.answer(old, buttonAt: 1)

        #expect(harness.resolved.isEmpty)
        #expect(harness.pane.ask?.request.offer == 4)
        #expect(harness.pane.ask?.draft.text == "")
    }

    @Test func anUnansweredAskGoesBackWhenOnlyTheAttachIsLost() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()

        harness.attach.end(.lost("reset"))

        #expect(harness.pane.ask == nil)
        #expect(harness.rejected == [PresentationAskRef(id: "a1", owner: 2, offer: 3)])
    }

    @Test func aMacTakingThePaneDropsTheCardAndHandsTheAskBack() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()

        harness.attach.role("follower", 2)

        #expect(harness.pane.phase == .takenBack)
        #expect(harness.pane.ask == nil)
        #expect(harness.rejected == [PresentationAskRef(id: "a1", owner: 2, offer: 3)])
    }

    @Test func aRegainedLeadRetiresTheCardBeforeReportingTheLeadAgain() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()
        let before = harness.link.sent.count

        harness.attach.role("leader", 3)

        let after = Array(harness.link.sent.dropFirst(before))
        let rejection = after.firstIndex { if case .askRejected = $0 { return true }; return false }
        let report = after.lastIndex { if case .leadReport(let report) = $0 { return !report.leaders.isEmpty }; return false }
        #expect(harness.pane.ask == nil)
        #expect(rejection != nil && report != nil && rejection! < report!)
        #expect(harness.pane.inputOpen)
    }

    @Test func aCardDismissedBeforeTheAttachIsReadyKeepsTypingClosedUntilItsOutput() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.role("leader", 1)
        harness.offer()

        harness.next(.askDismiss(PresentationAskRef(id: "a1", owner: 2)))

        #expect(harness.pane.ask == nil)
        #expect(!harness.pane.inputOpen)

        harness.attach.print("$ ")

        #expect(harness.pane.inputOpen)
    }

    @Test func aKeyEventHeldFromAReplacedAttachReachesNothing() async {
        let harness = Harness()
        await harness.typing()
        let held = harness.pane.screen.input.send

        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        harness.attach.role("leader", 2)
        harness.attach.print("$ ")
        held?(Data("z".utf8))
        #expect(harness.attach.sent.isEmpty)

        harness.pane.screen.input.send?(Data("y".utf8))

        #expect(harness.attach.sent == [Data("y".utf8)])
    }

    @Test(arguments: [nil, 0])
    func aSplitWithAHeldPaneOpensTheRunningOneAndNeverSwitchesToTheHeldOne(asking: Int?) async {
        let harness = Harness(panes: 2, asking: asking, held: [0])
        let running = harness.session.panes[1].identity
        #expect(harness.pane.pane.identity == running)
        await harness.typing()

        await harness.pane.switchPane(to: harness.session.panes[0].identity)

        #expect(harness.pane.pane.identity == running)
        #expect(harness.attaches.count == 1)
        #expect(harness.pane.inputOpen)
    }

    @Test func anAskOfferedAgainAfterAMoveToTheMacAndBackStartsFromAFreshDraft() async {
        let harness = Harness()
        await harness.typing()
        harness.offer(AskFixture.line)
        harness.pane.ask?.draft.text = "half typed"

        harness.attach.role("follower", 2)
        harness.pane.takeBack()
        harness.attach.role("leader", 3)
        harness.attach.print("$ ")
        harness.offer(AskFixture.line, offer: 4)

        #expect(harness.rejected == [PresentationAskRef(id: "a1", owner: 2, offer: 3)])
        #expect(harness.pane.ask?.request.offer == 4)
        #expect(harness.pane.ask?.draft.text == "")
    }

    @Test func aSplitSwitchAfterNextHandsTheNextStepBackAndAnswersNothingMore() async {
        let harness = Harness(kind: .server, panes: 2)
        await harness.typing()
        harness.offer(AskFixture.radio, pane: .identity(identity(harness)))
        harness.pane.answer(harness.pane.ask!, buttonAt: 1)
        harness.next(.askDismiss(PresentationAskRef(id: "a1", owner: 2)))
        harness.offer(AskFixture.radio, id: "a2", pane: .identity(identity(harness)), offer: 4)

        await harness.pane.switchPane(to: harness.session.panes[1].identity)

        #expect(harness.resolved.map(\.id) == ["a1"])
        #expect(harness.rejected == [PresentationAskRef(id: "a2", owner: 2, offer: 4)])
        #expect(harness.pane.ask == nil)
    }

    @Test func anAnsweredAskIsNotHandedBackWhenTheLeadGoes() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()
        harness.pane.answer(harness.pane.ask!, buttonAt: 1)

        harness.attach.role("follower", 2)

        #expect(harness.pane.ask == nil)
        #expect(harness.rejected.isEmpty)
    }

    @Test func aLostStreamDropsTheCardAndLeavesTheAskToTheHost() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()

        harness.transport.closes.last?("reset")
        await settle()

        #expect(harness.pane.ask == nil)
        #expect(harness.rejected.isEmpty)
        #expect(harness.pane.inputOpen)
    }

    @Test func theDeadlineTakesTheCardDownAndTypingResumes() async {
        let harness = Harness()
        await harness.typing()
        harness.offer(remaining: 30)
        await settle()

        harness.clock.fire(30)
        await settle()

        #expect(harness.pane.ask == nil)
        #expect(harness.pane.inputOpen)
        #expect(harness.rejected.isEmpty)
    }

    @Test func closingHandsAnUnansweredAskBackAfterWithdrawingTheLead() async {
        let harness = Harness(kind: .server)
        await harness.typing()
        harness.offer()

        await harness.pane.close()

        let sent = harness.transport.links[0].sent
        let rejection = sent.firstIndex { if case .askRejected = $0 { return true }; return false }
        let withdrawal = sent.lastIndex { if case .leadReport(let report) = $0 { return report.leaders.isEmpty }; return false }
        #expect(harness.pane.ask == nil)
        #expect(withdrawal != nil && rejection != nil && withdrawal! < rejection!)
    }
}

@MainActor
func settle() async {
    for _ in 0..<50 { await Task.yield() }
}
