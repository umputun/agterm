import agtermCore
import Foundation
import NIOSSH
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
        var attach: ((_ argv: [String], _ grid: PtyGrid, _ output: @escaping @MainActor (Data) -> Void,
                      _ end: @escaping @MainActor (AttachEnd) -> Void) -> PaneAttach)?
        var lookup: (() async -> CatalogLookup)?
        var connected: (() -> Bool)?
        var shows: ((UUID?, @escaping @MainActor (Bool) -> Void) -> Void)?
        var hostGrid: (() async -> PtyGrid?)?
        var stage: ((PastedImage) async -> PasteStaging.Reply)?
    }

    @MainActor
    final class Harness {
        let transport = Transport()
        let clock = Clock()
        var attaches: [Attach] = []
        var shown: [UUID?] = []
        /// holdPresence keeps the host's acknowledgement of the shown pane back until `acknowledge` runs.
        var holdPresence = false
        var acknowledge: ((Bool) -> Void)?
        var lookup = CatalogLookup.unknown
        var heldLookup: Once<CatalogLookup>?
        var holdLookups = false
        var lookups = 0
        var connected = true
        var hostGrids: [PtyGrid?]?
        var heldSize: Once<PtyGrid>?
        var copies: [Once<PasteStaging.Reply>] = []
        let session: CatalogSession
        let pane: PaneSession

        init(panes: Int = 1, asking: Int? = nil, held: Set<Int> = [], showing: Int? = nil, pageHost: PageHost? = nil,
             hostGrids: [PtyGrid?]? = nil) {
            self.hostGrids = hostGrids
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
                lookup: { _ in await hooks.lookup!() },
                connected: { hooks.connected!() },
                sleep: { await clock.wait($0) })
            environment.shows = { hooks.shows?($0, $1) }
            environment.pageHost = pageHost
            environment.keepsHostSize = { hooks.hostGrid != nil }
            environment.hostGrid = { _ in await hooks.hostGrid?() ?? nil }
            environment.stage = { await hooks.stage!($0) }
            pane = PaneSession(session: session, window: nil, host: .init(name: "studio", address: "studio"),
                               environment: environment, showing: showing.map { items[$0].identity })
            hooks.attach = { [weak self] argv, grid, output, end in
                let made = Attach(argv: argv, grid: grid, output: output, end: end)
                self?.attaches.append(made)
                return made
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
            hooks.stage = { [weak self] _ in
                let copy = Once<PasteStaging.Reply>()
                self?.copies.append(copy)
                return await copy.wait() ?? PasteStaging.Reply()
            }
            if hostGrids != nil {
                hooks.hostGrid = { [weak self] in
                    if let held = self?.heldSize { return await held.wait() }
                    guard let self, var grids = self.hostGrids, !grids.isEmpty else { return nil }
                    let next = grids.removeFirst()
                    self.hostGrids = grids
                    return next
                }
            }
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

        func page(_ source: PresentationPageSource) {
            next(.pageRequest(PresentationPage(page: UUID().uuidString, token: "t1", source: source, identity: "page", chromeless: false,
                                               javascript: false, navigation: false, browse: false, persistent: false,
                                               backgroundColor: nil, pane: .identity(pane.pane.identity), sizePercent: nil,
                                               follow: false)))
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
        #expect(harness.pane.screen.held != nil)
        harness.pane.screen.input.insert("ls\n")

        #expect(harness.pane.screen.held == nil)
        #expect(harness.pane.inputOpen)
        #expect(harness.attach.sent == [Data("ls".utf8), Data([0x0D])])
        #expect(harness.clears == [.select, .key, .submit])
    }

    // agy clears the screen and prints its whole conversation again 150 ms after a new size reaches it
    @Test(arguments: ["open", "reconnect", "take back"], [false, true])
    func aConversationPrintedAgainStaysHiddenUntilItStopsOrTheLimit(attach: String, endless: Bool) async {
        let harness = Harness()
        let screen = harness.pane.screen
        func conversation(_ lines: Int) -> String {
            "\u{1b}[2J\u{1b}[3J\u{1b}[H" + (1...lines).map { "line \($0)" }.joined(separator: "\r\n")
        }
        if attach == "open" {
            harness.pane.open()
            harness.pane.grid(cols: 60, rows: 20)
            harness.connect()
        } else {
            await harness.live()
            if attach == "reconnect" {
                harness.attach.end(.lost("reset"))
                harness.pane.grid(cols: 60, rows: 18)
            } else {
                harness.attach.role("follower", 2)
                harness.pane.takeBack()
            }
            #expect(screen.awaitingSnapshot)
            #expect(screen.held == nil)
        }
        harness.attach.print("\u{1b}[2J\u{1b}[H")
        await settle()
        harness.clock.fire(TerminalScreen.settle)
        await settle()
        harness.attach.role("leader", 3)
        harness.attach.print(conversation(100))
        #expect(screen.held?.cells.allSatisfy(\.isEmpty) == true)
        await settle()
        harness.clock.fire(TerminalScreen.settle)
        harness.attach.print(conversation(80))
        await settle()
        #expect(screen.held?.cells.allSatisfy(\.isEmpty) == true)

        harness.clock.fire(endless ? TerminalScreen.holdLimit : TerminalScreen.settle)
        if endless { harness.attach.print("\r\nline 80") }
        await settle()
        #expect(screen.held == nil)

        harness.pane.grid(cols: 60, rows: 10)
        let still = screen.held
        #expect(still?.cells.last?.map(\.text).joined().hasPrefix("line 80") == true)
        await settle()
        harness.clock.fire(TerminalScreen.settle)
        await settle()
        harness.attach.print("\u{1b}[2J\u{1b}[3J\u{1b}[H")
        harness.pane.grid(cols: 60, rows: 9)
        harness.attach.print("$ ")
        #expect(screen.held == still)
        await settle()
        harness.clock.fire(endless ? TerminalScreen.holdLimit : TerminalScreen.settle)
        await settle()
        #expect(screen.held == nil)
    }

    @Test func aMacTakingThePaneClosesInputAndWithdrawsTheLead() async {
        let harness = Harness()
        await harness.live()

        harness.attach.role("follower", 2)

        #expect(harness.pane.phase == .takenBack)
        #expect(!harness.pane.inputOpen)
        #expect(harness.leads.last == [])
    }

    @Test func closeWithdrawsTheLeadAndEndsTheAttachWithoutWaitingForTheMac() async {
        let harness = Harness()
        await harness.live()

        await harness.pane.close()

        #expect(harness.leads.last == [])
        #expect(!harness.pane.inputOpen)
        #expect(harness.attach.closed)
        #expect(harness.link.stopped)
        #expect(harness.pane.phase == .closed)
    }

    @Test func aBackgroundLeaveDuringASplitSwitchOpensNothingAndResumesTheShownSplit() async {
        let harness = Harness(panes: 2)
        await harness.live()
        let first = harness.session.panes[0].identity

        let switching = Task { await harness.pane.switchPane(to: harness.session.panes[1].identity) }
        let leaving = Task { await harness.pane.leaveForBackground() }
        await switching.value
        await leaving.value

        #expect(harness.transport.links.count == 1)
        #expect(harness.shown.last == .some(nil))
        await harness.pane.resume()
        #expect(harness.transport.links.count == 2)
        #expect(harness.pane.pane.identity == first)
    }

    @Test func keepingTheHostSizeAttachesAtItAndTheLayoutNeverResizesIt() async {
        let harness = Harness(hostGrids: [PtyGrid(cols: 160, rows: 50)])
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()

        #expect(harness.attach.grid == PtyGrid(cols: 160, rows: 50))
        #expect(harness.attach.claims)
        harness.pane.grid(cols: 100, rows: 12)
        #expect(harness.attach.resizes.isEmpty)
        #expect(harness.pane.screen.terminal.cols == 160)
    }

    @Test(arguments: [false, true])
    func aFailedSizeReadTakesNothingUntilAPickEvenAfterReturningAndEitherPickStillClaims(phoneSize: Bool) async {
        let harness = Harness(hostGrids: [nil, PtyGrid(cols: 160, rows: 50)])
        harness.lookup = .found(harness.session)
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        #expect(harness.attaches.isEmpty)
        #expect(harness.pane.phase == .sizeUnread)
        await harness.pane.leaveForBackground()
        await harness.pane.resume()
        harness.connect()
        await settle()
        #expect(harness.attaches.isEmpty)
        #expect(harness.pane.phase == .sizeUnread)

        if phoneSize { harness.pane.openAtPhoneSize() } else { harness.pane.retrySize() }
        await settle()

        #expect(harness.attach.grid == (phoneSize ? PtyGrid(cols: 60, rows: 20) : PtyGrid(cols: 160, rows: 50)))
        #expect(harness.attach.claims)
        #expect(harness.pane.phase == .opening)
    }

    @Test func aSizeReadFailingOnAReattachRetriesWithoutACardAndAGonePaneEndsAsGone() async {
        let harness = Harness(hostGrids: [PtyGrid(cols: 160, rows: 50), nil, PtyGrid(cols: 160, rows: 50), nil])
        harness.lookup = .found(harness.session)
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)

        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        #expect(harness.pane.phase == .reconnecting)
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 2))
        await settle()
        #expect(harness.attaches.count == 2)
        #expect(!harness.attach.claims)
        #expect(harness.attach.grid == PtyGrid(cols: 160, rows: 50))
        harness.attach.role("leader", 2)

        harness.lookup = .missing
        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        #expect(harness.pane.phase == .gone)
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

    @Test(arguments: ["part", "released", "covered", "follower", "cleared", "quiet"])
    func aSecondDropKeepsNewOutputEvenBeforeADraw(reached: String) async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        #expect(harness.pane.reconnecting)
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role(reached == "follower" ? "follower" : "leader", 2)
        #expect(screen.terminal === first)
        #expect(harness.pane.reconnecting == (reached != "follower"))
        #expect(!harness.pane.showsOpeningIndicator)
        if reached == "covered" {
            harness.offer()
            #expect(harness.pane.ask != nil)
        }
        if reached == "quiet" {
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
            #expect(screen.terminal !== first)
        }
        if reached == "cleared" {
            harness.attach.print((1...40).map { "\r\nline \($0)" }.joined() + "\u{1b}[2J\u{1b}[H")
            #expect(screen.terminal.history.above)
        } else {
            harness.attach.print("part")
            if reached == "released" {
                screen.release()
                harness.attach.print(" still waiting for a draw")
            }
        }
        let second = screen.terminal
        #expect(second !== first)
        #expect(!harness.pane.reconnecting)
        harness.attach.end(.lost("reset"))
        #expect(screen.terminal === second)
        #expect(screen.held == nil)
        if reached == "cleared" {
            second.scroll(-10)
            #expect(second.frame().cells.first?.map(\.text).joined().hasPrefix("line") == true)
        } else {
            #expect(second.frame().cells.first?.map(\.text).joined().hasPrefix("part") == true)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func aPictureAloneSurvivesASecondDrop(afterQuiet: Bool, offscreen: Bool) async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        if afterQuiet {
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
        }
        // a single red pixel, with no text or placeholder cells
        let picture = "\u{1b}_Ga=T,f=24,s=1,v=1,c=1,r=1,i=42,q=2;/wAA\u{1b}\\"
        harness.attach.print(picture + (offscreen ? String(repeating: "\r\n", count: 25) : ""))
        let current = screen.terminal
        #expect(current !== first)
        #expect(screen.held != nil)
        await settle()
        harness.clock.fire(TerminalScreen.settle)
        await settle()
        #expect(screen.held == nil)
        #expect(current.frame().images.count == (offscreen ? 0 : 1))
        #expect(!current.isBlank)
        #expect(current.frame().cells.allSatisfy { $0.allSatisfy(\.text.isEmpty) })
        harness.attach.end(.lost("reset"))
        #expect(screen.terminal === current)
        if offscreen { screen.terminal.scroll(-25) }
        #expect(screen.terminal.frame().images.count == 1)
    }

    @Test(arguments: [false, true], [false, true])
    func aBlankFollowerForgetsTheOldScreenOnLeaveAndTakeBack(takeBack: Bool, afterQuiet: Bool) async {
        let harness = Harness()
        await harness.live()
        let pane = harness.pane
        harness.attach.end(.lost("reset"))
        pane.grid(cols: 60, rows: 18)
        harness.attach.role("follower", 2)
        if afterQuiet {
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
            #expect(pane.screen.terminal.isBlank)
        }
        if takeBack {
            pane.takeBack()
            #expect(harness.attach.claims)
            harness.attach.role("leader", 3)
        } else {
            await pane.leaveForBackground()
            await pane.resume()
            harness.connect()
            #expect(pane.phase == .takenBack)
        }
        #expect(pane.screen.terminal.isBlank)
    }

    @Test(arguments: [false, true])
    func aClearedReadRetiresTheOldScreenBeforeItCanReturn(afterQuiet: Bool) async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        if afterQuiet {
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
        }
        harness.attach.print((afterQuiet ? "updated" : "path") + "\u{1b}[2K")
        let current = screen.terminal
        #expect(current !== first)
        #expect(current.isBlank)
        harness.attach.end(.lost("reset"))
        #expect(screen.terminal === current)
        #expect(screen.terminal.isBlank)
    }

    @Test func aBlankReadKeepsTheOldTerminalUntilQuiet() async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        harness.attach.print(String(repeating: "\r\n", count: 25))
        #expect(screen.terminal === first)
        #expect(harness.pane.reconnecting)
        #expect(!harness.pane.inputOpen)
        await settle()
        harness.clock.fire(PaneSession.quiet)
        await settle()
        #expect(screen.terminal !== first)
        #expect(screen.terminal.history.above)
        #expect(screen.terminal.isBlank)
        harness.attach.end(.lost("reset"))
        #expect(screen.terminal === first)
    }

    @Test(arguments: [false, true])
    func leavingBeforeTheReplacementRoleKeepsTheOldScreen(started: Bool) async {
        let harness = Harness()
        await harness.live()
        let pane = harness.pane
        let terminal = pane.screen.terminal
        harness.attach.print((1...40).map { "\r\nline \($0)" }.joined())
        harness.attach.end(.lost("reset"))
        if started { pane.grid(cols: 60, rows: 18) }
        #expect(!pane.screen.terminal.isBlank)
        await pane.leaveForBackground()
        await pane.resume()
        #expect(pane.screen.terminal === terminal)
        #expect(pane.screen.held == nil)
        pane.screen.terminal.scroll(-10)
        #expect(pane.screen.terminal.frame().cells.last?.map(\.text).joined().hasPrefix("line 30") == true)
        #expect(!pane.inputOpen)
    }

    @Test func takingBackAfterAReconnectKeepsTheFollowersTextDuringTheSizeRead() async {
        let grid = PtyGrid(cols: 80, rows: 24)
        let harness = Harness(hostGrids: [grid, grid, grid])
        let pane = harness.pane
        pane.open()
        pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)
        harness.attach.print("old")
        harness.attach.end(.lost("reset"))
        pane.grid(cols: 60, rows: 18)
        await settle()
        harness.attach.role("follower", 2)
        harness.attach.print("current")
        let current = pane.screen.terminal
        pane.takeBack()
        #expect(harness.attaches.count == 2)
        #expect(pane.screen.terminal === current)
        #expect(pane.screen.held == nil)
        #expect(pane.screen.terminal.frame().cells.first?.map(\.text).joined().hasPrefix("current") == true)
        await settle()
        #expect(harness.attaches.count == 3)
        #expect(pane.screen.terminal === current)
    }

    @Test(arguments: [false, true])
    func shellRepairRetainsTheOldTerminalIfItsReplacementDropsEmpty(afterQuiet: Bool) async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        harness.attach.print("\u{1b}[?1049h")
        harness.attach.print("\u{1b}[?1049l")
        await settle()
        harness.clock.fire(PaneSession.quiet)
        await settle()
        #expect(harness.attaches.count == 3)
        if afterQuiet {
            harness.attach.role("leader", 3)
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
            #expect(screen.terminal.isBlank)
        }
        harness.attach.end(.lost("reset"))
        #expect(screen.terminal === first)
    }

    @Test(arguments: ["repair", "take back", "before take back"])
    func aStreamDropKeepsTheBannerThroughTheNextSnapshot(scenario: String) async {
        let grid = PtyGrid(cols: 80, rows: 24)
        let harness = Harness(hostGrids: [grid, grid])
        let pane = harness.pane
        pane.open()
        pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)
        let size = Once<PtyGrid>()
        let takeBack = scenario != "repair"
        if takeBack {
            harness.attach.print("$ ")
            harness.attach.role("follower", 2)
            harness.heldSize = size
            if scenario != "before take back" { pane.takeBack() }
        } else {
            harness.attach.print("\u{1b}[?1049hprogram")
            harness.attach.print("\u{1b}[?1049l$ ")
        }
        await settle()
        #expect(!pane.reconnecting)
        harness.transport.closes.last?("reset")
        if scenario == "before take back" { pane.takeBack() }
        #expect(pane.reconnecting)
        #expect(!pane.showsOpeningIndicator)
        harness.pane.connected()
        harness.clock.fire(1)
        await settle()
        harness.connect()
        if takeBack { size.fire(grid) }
        await settle()
        #expect(harness.attaches.count == 2)
        harness.attach.role("leader", 3)
        #expect(pane.reconnecting)
        harness.attach.print("\u{1b}[H")
        #expect(pane.reconnecting)
        harness.attach.print("$ ")
        #expect(!pane.reconnecting)
    }

    @Test func anInlineImageInScrollbackReplacesTheOldScreen() async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        let picture = "\u{1b}_Ga=T,U=1,f=24,s=1,v=1,c=1,r=1,i=42,q=2;/wAA\u{1b}\\"
        let placeholder = "\u{1b}[38;2;0;0;42m\u{10EEEE}\u{305}\u{305}"
        harness.attach.print(picture + placeholder + String(repeating: "\r\n", count: 25))
        let replacement = screen.terminal
        #expect(replacement !== first)
        #expect(replacement.frame().images.isEmpty)
        #expect(!replacement.history.below)
        harness.attach.end(.lost("reset"))
        #expect(screen.terminal === replacement)
        replacement.scroll(-25)
        #expect(replacement.frame().images.count == 1)
    }

    @Test func styledBlankLinesLeaveTheOldScreenReadable() async {
        let harness = Harness()
        await harness.live()
        let screen = harness.pane.screen
        let first = screen.terminal
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        harness.attach.print(String(repeating: "\u{1b}[38;2;4;5;6m\r\n", count: 240))
        #expect(screen.terminal === first)
        harness.attach.print("\u{1b}[mnew\u{1b}[2K")
        #expect(screen.terminal !== first)
        #expect(screen.terminal.isBlank)
    }

    @Test func aBlankFollowerReplacesTheOldScreenAfterQuiet() async {
        let harness = Harness()
        await harness.live()
        let pane = harness.pane
        let first = pane.screen.terminal
        harness.attach.end(.lost("reset"))
        pane.grid(cols: 60, rows: 18)
        harness.attach.role("follower", 2)
        #expect(pane.phase == .takenBack)
        #expect(pane.screen.terminal === first)
        await settle()
        harness.clock.fire(PaneSession.quiet)
        await settle()
        #expect(pane.screen.terminal !== first)
        #expect(pane.screen.terminal.isBlank)
        #expect(!pane.inputOpen)
        #expect(!pane.reconnecting)
    }

    @Test func takingBackDoesNotShowAReconnectBannerOrInheritTheFollowersTimer() async {
        let harness = Harness()
        await harness.live()
        let pane = harness.pane
        harness.attach.role("follower", 2)
        await settle()
        pane.takeBack()
        #expect(!pane.reconnecting)
        harness.attach.role("leader", 3)
        harness.clock.fire(PaneSession.quiet)
        await settle()
        #expect(pane.screen.awaitingSnapshot)
        #expect(!pane.reconnecting)
        #expect(!pane.resizable)
        #expect(pane.showsOpeningIndicator)
        harness.attach.print("$ ")
        #expect(pane.resizable)
        #expect(pane.showsOpeningIndicator)
        await settle()
        harness.clock.fire(TerminalScreen.settle)
        await settle()
        #expect(!pane.showsOpeningIndicator)
    }

    @Test(arguments: ["prompt", "quiet", "same packet"])
    func leavingAlternateBeforeQuietRestoresShellHistoryEvenWithoutAcknowledgement(exit: String) async {
        let harness = Harness()
        harness.holdPresence = true
        await harness.live()
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        let second = harness.attach
        if exit == "same packet" {
            second.print("\u{1b}]2;zmx-role;\(second.nonce):leader:2\u{07}\u{1b}[?1049h")
        } else {
            second.role("leader", 2)
            second.print("\u{1b}[?1049h")
        }
        #expect(harness.pane.screen.awaitingSnapshot)
        second.print("\u{1b}[?1049l" + (exit == "quiet" ? "" : "$ "))
        if exit == "quiet" {
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
        }
        #expect(harness.attaches.count == 3)
        #expect(!harness.attach.claims)
        #expect(harness.attach.reclaim == second.nonce)
        #expect(!harness.pane.reconnecting)
        harness.attach.role("leader", 3)
        #expect(!harness.pane.reconnecting)
        harness.attach.print("$ ")
        #expect(!harness.pane.inputOpen)
        harness.acknowledge?(true)
        #expect(harness.pane.inputOpen)
        #expect(harness.attaches.count == 3)
    }

    @Test func alternateAndPromptInOneReadRestoreShellHistoryOnEveryDrop() async {
        let harness = Harness()
        await harness.live()
        for rows in [18, 20] {
            harness.attach.end(.lost("reset"))
            harness.pane.grid(cols: 60, rows: rows)
            let current = harness.attach
            current.role("leader", 2)
            if rows == 18 {
                current.print("\u{1b}[?1049hprogram\u{1b}[?1049l$ ")
            } else {
                current.print("\u{1b}[?1049")
                current.print("hprogram\u{1b}[?1049l$ ")
            }
            #expect(current.closed)
            #expect(harness.attach.reclaim == current.nonce)
            #expect(!harness.pane.reconnecting)
            harness.attach.role("leader", 3)
            harness.attach.print("$ ")
            #expect(harness.pane.inputOpen)
        }
        #expect(harness.attaches.count == 5)
    }

    @Test func shellHistoryRepairWaitsForThePresentationStreamToReturn() async {
        let harness = Harness()
        harness.holdPresence = true
        await harness.live()
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        let second = harness.attach
        second.role("leader", 2)
        second.print("\u{1b}[?1049h")
        harness.transport.closes.last?("reset")
        second.print("\u{1b}[?1049l$ ")
        #expect(!second.closed)
        #expect(!harness.pane.reconnecting)

        harness.pane.connected()
        harness.clock.fire(1)
        await settle()
        harness.connect()
        #expect(harness.transport.links.count == 2)
        #expect(harness.attaches.count == 3)
        #expect(second.closed)
        #expect(harness.attach.reclaim == second.nonce)
        #expect(!harness.pane.reconnecting)
        harness.attach.role("leader", 3)
        harness.attach.print("$ ")
        harness.acknowledge?(true)
        #expect(harness.pane.inputOpen)
    }

    @Test(arguments: ["ask", "page", "both"])
    func shellRepairWaitsForTheLastCoverWithoutWaitingForTyping(cover: String) async throws {
        let harness = Harness()
        let pane = harness.pane
        defer { pane.pages.takeDown() }
        harness.holdPresence = true
        pane.open()
        pane.grid(cols: 60, rows: 20)
        harness.connect()
        let original = harness.attach
        original.role("leader", 1)
        original.print("\u{1b}[?1049hprogram")
        if cover != "ask" { harness.page(.url("http://127.0.0.1:1/")) }
        let page = pane.pages.covering
        if cover != "page" {
            harness.offer(AskFixture.line)
            pane.ask?.draft.text = "unfinished answer"
        }
        let card = pane.ask
        original.print("\u{1b}[?1049l$ ")
        #expect(!original.closed)
        #expect(!pane.inputOpen)
        #expect(harness.rejected.isEmpty)
        if cover != "page" {
            let shown = try #require(pane.ask)
            #expect(shown === card)
            #expect(shown.draft.text == "unfinished answer")
            pane.answer(shown, buttonAt: 1)
            #expect(harness.resolved.first?.text == "unfinished answer")
            #expect(!original.closed)
            harness.next(.askDismiss(shown.ref))
        }
        if cover != "ask" {
            let shown = try #require(pane.pages.covering)
            #expect(shown === page)
            #expect(pane.pageInput)
            #expect(!original.closed)
            pane.pages.close(shown)
        }
        #expect(original.closed)
        #expect(harness.attaches.count == 2)
        #expect(harness.attach.reclaim == original.nonce)
        #expect(!harness.attach.claims)
        harness.attach.role("leader", 2)
        harness.attach.print("$ ")
        #expect(!pane.inputOpen)
        harness.acknowledge?(true)
        #expect(pane.inputOpen)
        #expect(harness.attaches.count == 2)
    }

    @Test func hidingAPageOverAnIdleShellKeepsItsAttachUntilThePageCloses() async throws {
        let harness = Harness()
        let pane = harness.pane
        defer { pane.pages.takeDown() }
        pane.open()
        pane.grid(cols: 60, rows: 20)
        harness.connect()
        let original = harness.attach
        original.role("leader", 1)
        original.print("\u{1b}[?1049hprogram")
        harness.page(.url("http://127.0.0.1:1/"))
        let page = try #require(pane.pages.covering)
        original.print("\u{1b}[?1049l$ ")
        pane.pages.hideAll()
        #expect(pane.inputOpen)
        #expect(!original.closed)
        #expect(harness.attaches.count == 1)
        original.print("\u{1b}]2;shell\u{07}")
        #expect(!original.closed)
        pane.screen.input.insert("x")
        #expect(original.sent.last == Data("x".utf8))
        pane.pages.setHidden(page, false)
        #expect(pane.pages.covering === page)
        #expect(pane.pageInput)
        pane.pages.hideAll()
        pane.pages.close(page)
        #expect(original.closed)
        #expect(harness.attaches.count == 2)
        #expect(harness.attach.reclaim == original.nonce)
    }

    @Test(arguments: [false, true])
    func aFailedSizeReadShowsTheBannerUntilTheRepairHasOutput(prompt: Bool) async {
        let grid = PtyGrid(cols: 80, rows: 24)
        let harness = Harness(hostGrids: [grid, nil, grid])
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)
        harness.attach.print("\u{1b}[?1049hprogram")
        harness.attach.print("\u{1b}[?1049l" + (prompt ? "$ " : ""))
        #expect(!harness.pane.reconnecting)
        await settle()
        #expect(harness.pane.reconnecting)
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        #expect(harness.attaches.count == 2)
        harness.attach.role("leader", 2)
        #expect(harness.pane.reconnecting)
        harness.attach.print("\u{1b}[H")
        #expect(harness.pane.reconnecting)
        #expect(!harness.pane.inputOpen)
        harness.attach.print("$ ")
        #expect(!harness.pane.reconnecting)
    }

    @Test(arguments: [false, true])
    func aRepairShowsTheBannerIfTheStreamDropsDuringTheSizeRead(returnsFirst: Bool) async {
        let grid = PtyGrid(cols: 80, rows: 24)
        let harness = Harness(hostGrids: [grid, grid])
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        let size = Once<PtyGrid>()
        harness.heldSize = size
        harness.attach.role("leader", 1)
        harness.attach.print("\u{1b}[?1049hprogram")
        harness.attach.print("\u{1b}[?1049l$ ")
        await settle()
        #expect(!harness.pane.reconnecting)
        harness.transport.closes.last?("reset")
        #expect(harness.pane.reconnecting)
        harness.heldSize = nil
        if !returnsFirst {
            size.fire(grid)
            await settle()
        }
        harness.pane.connected()
        harness.clock.fire(1)
        await settle()
        harness.connect()
        #expect(harness.pane.reconnecting)
        if returnsFirst { size.fire(grid) }
        await settle()
        #expect(harness.attaches.count == 2)
        harness.attach.role("leader", 2)
        #expect(harness.pane.reconnecting)
        harness.attach.print("$ ")
        #expect(!harness.pane.reconnecting)
    }

    @Test func restoringShellHistoryAtTheMacsSizeDoesNotShowAReconnectBanner() async {
        let grid = PtyGrid(cols: 80, rows: 24)
        let harness = Harness(hostGrids: [grid, grid])
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)
        harness.attach.print("\u{1b}[?1049hprogram")
        harness.attach.print("\u{1b}[?1049l$ ")
        #expect(!harness.pane.reconnecting)
        #expect(harness.pane.showsOpeningIndicator)
        await settle()
        #expect(harness.attaches.count == 2)
        #expect(!harness.pane.reconnecting)
        #expect(harness.pane.showsOpeningIndicator)
        harness.attach.role("leader", 2)
        #expect(!harness.pane.reconnecting)
        #expect(harness.pane.showsOpeningIndicator)
        harness.attach.print("$ ")
        #expect(harness.pane.showsOpeningIndicator)
        await settle()
        harness.clock.fire(TerminalScreen.settle)
        await settle()
        #expect(!harness.pane.showsOpeningIndicator)
    }

    @Test func refittingADisconnectedFullScreenProgramKeepsEveryRow() {
        let screen = TerminalScreen(cols: 20, rows: 4)
        screen.feed(Data("\u{1b}[?1049hfirst\r\nsecond\r\nthird\r\nlast".utf8))
        let before = screen.terminal.frame()
        #expect(before.cells.count == 4)
        screen.refit(cols: 20, rows: 3)
        #expect(screen.terminal.frame().cells == before.cells)
    }

    @Test(arguments: ["cleared", "role", "silent"])
    func historyStaysReadableThroughAnAttemptThatDropsWithoutText(reached: String) async {
        let harness = Harness()
        let screen = harness.pane.screen
        func row(_ cells: [VTCell]?) -> String { (cells ?? []).map(\.text).joined() }
        await harness.live()
        let original = harness.attach
        harness.attach.print((1...40).map { "\r\nline \($0)" }.joined())
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        #expect(harness.attaches.count == 2)

        harness.attach.print("\u{1b}[2J\u{1b}[H")
        if reached != "cleared" { harness.attach.role("leader", 2) }
        if reached == "silent" {
            await settle()
            harness.clock.fire(PaneSession.quiet)
            await settle()
            harness.clock.fire(TerminalScreen.settle)
            await settle()
        }
        harness.attach.end(.lost("reset"))

        #expect(harness.pane.phase == .reconnecting)
        #expect(screen.held == nil)
        var shown = screen.terminal.frame().cells
        #expect(shown.count == 18)
        #expect(row(shown.last).hasPrefix("line 40"))
        screen.terminal.scroll(-10)
        shown = screen.terminal.frame().cells
        #expect(row(shown.last).hasPrefix("line 30"))

        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: reached == "cleared" ? 2 : 1))
        await settle()
        #expect(harness.attaches.count == 3)
        shown = screen.terminal.frame().cells
        #expect(row(shown.last).hasPrefix("line 30"))
        original.print("stale")
        #expect(row(screen.terminal.frame().cells.last).hasPrefix("line 30"))
        harness.attach.role("leader", 3)
        harness.attach.print("new")

        shown = screen.terminal.frame().cells
        #expect(shown.count == 18)
        #expect(row(shown.first).hasPrefix("new"))
        #expect(harness.pane.inputOpen)
        #expect(harness.attach.sent.isEmpty)
    }

    @Test func theHostsLookOutlivesAReattachAndNeverUndoesWhatTheProgramSet() async {
        let harness = Harness()
        await harness.live()
        let look = PresentationAppearance(foreground: "#073642", background: "#fdf6e3", cursor: "red", palette: [], cursorStyle: "bar",
                                          cursorBlink: nil)
        harness.next(.appearance(look))

        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        harness.attach.role("leader", 2)
        harness.attach.print("$ ")

        var frame = harness.pane.screen.terminal.frame()
        #expect(frame.background == 0xfdf6e3)
        #expect(frame.foreground == 0x073642)
        #expect(frame.cursor?.shape == .bar)
        #expect(frame.cursor?.color == 0xff0000)
        #expect(frame.cursor?.blinking == true)

        harness.attach.print("\u{1b}[?12l")
        var lighter = look
        lighter.background = "#eee8d5"
        harness.next(.appearance(lighter))
        frame = harness.pane.screen.terminal.frame()
        #expect(frame.background == 0xeee8d5)
        #expect(frame.cursor?.blinking == false)

        harness.attach.print("\u{1b}]11;#000000\u{7}\u{1b}[1 q")
        frame = harness.pane.screen.terminal.frame()
        #expect(frame.background == 0)
        #expect(frame.cursor?.shape == .block)
        #expect(frame.cursor?.blinking == true)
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

    @Test func aTakeBackWhoseSizeJudgmentOutlastsTheDeadlineRetriesAfterwards() async {
        let harness = Harness(hostGrids: [PtyGrid(cols: 160, rows: 50), nil, PtyGrid(cols: 160, rows: 50)])
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)
        harness.attach.role("follower", 2)
        harness.holdLookups = true
        harness.pane.takeBack()
        await settle()

        harness.clock.fire(PaneSession.openDeadline)
        await settle()
        guard case .failed = harness.pane.phase else { Issue.record("not failed: \(harness.pane.phase)"); return }
        harness.heldLookup?.fire(.found(harness.session))
        await settle()

        harness.pane.retry()
        await settle()
        #expect(harness.attaches.count == 2)
        #expect(harness.attach.claims)
    }

    @Test func anOpenLeftForTheBackgroundIsNotFailedByItsOldDeadline() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await harness.pane.leaveForBackground()

        harness.clock.fire(PaneSession.openDeadline)
        await settle()
        #expect(harness.pane.phase == .opening)
        await harness.pane.resume()
        harness.connect()
        harness.attach.role("leader", 1)
        await settle()
        #expect(harness.pane.phase == .live)
    }

    @Test func aFirstOpenDroppedBeforeAnswerStillTimesOutAfterABackgroundTrip() async {
        let harness = Harness()
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        harness.attach.end(.lost("reset"))
        await settle()
        #expect(harness.pane.phase == .reconnecting)
        await harness.pane.leaveForBackground()
        await harness.pane.resume()
        await settle()
        #expect(harness.pane.reconnecting)

        harness.clock.fire(PaneSession.openDeadline)
        await settle()
        guard case .failed = harness.pane.phase else { Issue.record("not failed: \(harness.pane.phase)"); return }
    }

    @Test func aReattachTakesTheZmxPathTheFreshCatalogLists() async {
        let harness = Harness(hostGrids: [PtyGrid(cols: 160, rows: 50), nil, PtyGrid(cols: 160, rows: 50)])
        harness.pane.open()
        harness.pane.grid(cols: 60, rows: 20)
        harness.connect()
        await settle()
        harness.attach.role("leader", 1)
        var moved = harness.session
        moved.panes = [CatalogPane(identity: moved.panes[0].identity, daemon: moved.panes[0].daemon,
                                   endpoint: ControlZmxEndpoint(executable: "/opt/moved/zmx", socketDirectory: "/tmp/zmx"))]
        harness.lookup = .found(moved)

        harness.attach.end(.lost("reset"))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 2))
        await settle()
        #expect(harness.attaches.count == 2)
        #expect(harness.attach.argv.contains { $0.contains("/opt/moved/zmx") })
    }

    @Test func nothingAttachesDuringALeave() async {
        let harness = Harness()
        await harness.live()

        let closing = Task { await harness.pane.close() }
        let during = Task {
            #expect(harness.pane.isLeaving)
            harness.connect()
            harness.pane.grid(cols: 40, rows: 10)
            harness.attach.role("leader", 3)
            harness.attach.end(.lost("reset"))
            #expect(harness.pane.phase == .live)
        }
        await during.value
        await closing.value
        #expect(harness.leads.last == [])
        harness.clock.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        await settle()

        #expect(harness.attaches.count == 1)
        #expect(harness.pane.phase == .closed)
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

    @Test func aSendPressesReturnInItsOwnWriteAfterTheGapAndNotOnceInputClosedMeanwhile() async {
        let harness = Harness()
        await harness.typing()

        #expect(harness.pane.send("hi", to: identity(harness)) == .sent)
        await settle()
        #expect(harness.attach.sent == [Data("hi".utf8)])
        #expect(harness.pane.sending)
        harness.clock.fire(PaneSession.returnGap)
        await settle()
        #expect(harness.attach.sent == [Data("hi".utf8), Data([0x0D])])
        #expect(!harness.pane.sending)

        #expect(harness.pane.send("rm", to: identity(harness)) == .sent)
        await settle()
        harness.attach.role("follower", 2)
        harness.attach.role("leader", 3)
        harness.attach.print("$ ")
        harness.clock.fire(PaneSession.quiet)
        await settle()
        #expect(harness.pane.inputOpen)
        harness.clock.fire(PaneSession.returnGap)
        await settle()
        #expect(harness.attach.sent == [Data("hi".utf8), Data([0x0D]), Data("rm".utf8)])
        #expect(!harness.pane.sending)

        #expect(harness.pane.send("mv", to: identity(harness)) == .sent)
        await settle()
        harness.attach.role("leader", 4)
        harness.clock.fire(PaneSession.returnGap)
        await settle()
        #expect(harness.attach.sent == [Data("hi".utf8), Data([0x0D]), Data("rm".utf8), Data("mv".utf8)])
        #expect(!harness.pane.sending)
    }

    @Test func anImagesPathIsTypedWithoutAReturnAndNeverOnceInputClosedDuringItsCopy() async {
        let harness = Harness()
        await harness.typing()
        let image = PastedImage(data: Data([1]), name: "a.png")

        harness.pane.screen.input.ctrlLatched = true
        harness.pane.paste { image }
        await settle()
        #expect(!harness.pane.screen.input.ctrlLatched)
        harness.pane.screen.input.ctrlLatched = true
        harness.copies[0].fire(PasteStaging.Reply(paths: ["/tmp/my shot.png"]))
        await settle()
        let typed = [Data(#"/tmp/my\ shot.png"#.utf8)]
        #expect(harness.attach.sent == typed)
        #expect(!harness.pane.pasting && harness.pane.screen.input.ctrlLatched)

        harness.pane.paste { image }
        await settle()
        harness.attach.role("follower", 2)
        harness.attach.role("leader", 3)
        harness.attach.print("$ ")
        harness.clock.fire(PaneSession.quiet)
        await settle()
        #expect(harness.pane.inputOpen && !harness.pane.pasting && harness.pane.pasteFailure != nil)
        harness.pane.paste { image }
        await settle()
        harness.copies[1].fire(PasteStaging.Reply(paths: ["/tmp/late.png"]))
        await settle()
        #expect(harness.attach.sent == typed)
        #expect(harness.pane.pasting)
        harness.copies[2].fire(PasteStaging.Reply())
        await settle()
    }

    @Test func closingHandsAnUnansweredAskBackAfterWithdrawingTheLead() async {
        let harness = Harness()
        await harness.typing()
        harness.offer()

        await harness.pane.close()

        let sent = harness.transport.links[0].sent
        let rejection = sent.firstIndex { if case .askRejected = $0 { return true }; return false }
        let withdrawal = sent.lastIndex { if case .leadReport(let report) = $0 { return report.leaders.isEmpty }; return false }
        #expect(harness.pane.ask == nil)
        #expect(withdrawal != nil && rejection != nil && withdrawal! < rejection!)
    }

    @Test func aCoveringPageTakesInputFromTheTerminalAndAnAskOrALostLeadLeavesNeitherTakingIt() async {
        let harness = Harness()
        defer { harness.pane.pages.takeDown() }
        await harness.typing()

        harness.page(.url("http://127.0.0.1:1/"))
        harness.pane.screen.input.insert("x")

        #expect(harness.pane.pages.covering != nil)
        #expect(harness.pane.pageInput)
        #expect(!harness.pane.inputOpen)
        #expect(harness.attach.sent.isEmpty)

        harness.offer(AskFixture.radio, pane: .identity(identity(harness)))

        #expect(harness.pane.ask != nil)
        #expect(!harness.pane.pageInput)
        #expect(!harness.pane.inputOpen)

        harness.next(.askDismiss(PresentationAskRef(id: "a1", owner: 2)))

        #expect(harness.pane.ask == nil)
        #expect(harness.pane.pageInput)
        #expect(!harness.pane.inputOpen)

        harness.attach.role("follower", 2)

        #expect(!harness.pane.pageInput)
        #expect(!harness.pane.inputOpen)
    }

    @Test func aRefusedForwardUpgradesTheKeyOnceAndACurrentKeyFailsThePage() async throws {
        let keys = FakeKeys()
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let parent = try await SSHParent.connect(to: SSHTarget(host: "127.0.0.1", port: server.port, user: "me"),
                                                 key: NIOSSHPrivateKey(p256Key: keys.key), check: .pinned(server.hostKey.publicKey),
                                                 deadline: 10, sleep: { try? await Task.sleep(for: .seconds($0)) })
        defer { parent.close() }
        var refuse: (@Sendable () -> Void)?
        var upgrades = 0
        let host = PageHost(channel: { _ in fatalError("no channel expected") },
                            forward: { page, onRefused in refuse = onRefused; return PhoneForward(page, over: parent, onRefused: onRefused) },
                            upgradeKey: { upgrades += 1; return .current })
        let harness = Harness(pageHost: host)
        defer { harness.pane.pages.takeDown() }
        await harness.typing()
        harness.page(.forwarded("http://127.0.0.1:8000/"))
        let page = try #require(harness.pane.pages.pages.first)

        refuse?()
        refuse?()

        #expect(await eventually { page.overlay.loadFailurePinned })
        #expect(upgrades == 1)
        // swift-nio-ssh traps on a port above UInt16.max
        #expect(PhoneForward(try #require(ForwardedPage("http://127.0.0.1:65536/")), over: parent, onRefused: {}) == nil)
    }

    @Test func aLinkToTheHostsLoopbackOpensThroughAForwardUnseenByTheHostAndOutlivesALostConnection() async throws {
        var asked: [Int] = []
        let host = PageHost(channel: { _ in fatalError("no channel expected") }, forward: { page, _ in asked.append(page.port); return nil },
                            upgradeKey: { .current })
        let harness = Harness(pageHost: host)
        defer { harness.pane.pages.takeDown() }
        await harness.typing()
        let pages = harness.pane.pages, pane = harness.pane.pane.identity
        let link = try #require(URL(string: "http://localhost:3000/x"))
        func reports() -> Int {
            harness.transport.links.flatMap(\.sent).filter {
                switch $0 {
                case .pageState, .pageClosed: true
                default: false
                }
            }.count
        }

        pages.open(try #require(ForwardedPage(link.absoluteString)), at: link, pane: pane)
        await settle()
        #expect(asked == [3000])
        #expect(pages.covering?.overlay.loadFailurePinned == true)
        #expect(!harness.pane.inputOpen)
        #expect(reports() == 0)

        harness.page(.url("https://a.io"))
        #expect(pages.pages.count == 2)
        pages.takeDown()
        await settle()
        let reported = reports()

        pages.reopenLink(pane: UUID())
        #expect(pages.pages.isEmpty)
        pages.reopenLink(pane: pane)
        pages.reopenLink(pane: pane)
        #expect(asked == [3000, 3000])
        #expect(pages.pages.count == 1)

        pages.close(try #require(pages.covering))
        pages.reopenLink(pane: pane)
        await settle()
        #expect(pages.pages.isEmpty)
        #expect(reports() == reported)
    }

    private func linkHost(connected: @escaping @MainActor () -> Bool = { true }) -> PageHost {
        PageHost(channel: { _ in fatalError("no channel expected") }, forward: { _, _ in nil }, upgradeKey: { .current }, connected: connected)
    }

    private func openLink(in harness: Harness) throws {
        let link = try #require(URL(string: "http://localhost:3000/x"))
        harness.pane.pages.open(try #require(ForwardedPage(link.absoluteString)), at: link, pane: harness.pane.pane.identity)
    }

    @Test func aLinksPageReturnsWithAStreamThatDroppedAloneButNotOnceTheLeadIsGone() async throws {
        let harness = Harness(pageHost: linkHost())
        defer { harness.pane.pages.takeDown() }
        await harness.typing()
        try openLink(in: harness)

        harness.transport.closes.last?("reset")
        #expect(harness.pane.pages.pages.isEmpty)
        harness.pane.connected()
        harness.clock.fire(1)
        await settle()
        harness.connect()
        #expect(harness.transport.links.count == 2)
        #expect(harness.pane.phase == .live)
        #expect(harness.pane.pages.covering?.slot == "Link")
        #expect(!harness.pane.inputOpen)

        harness.transport.closes.last?("reset")
        harness.attach.role("follower", 2)
        harness.pane.connected()
        harness.clock.fire(1)
        await settle()
        harness.connect()
        #expect(harness.transport.links.count == 3)
        #expect(harness.pane.pages.pages.isEmpty)
    }

    @Test func aLinkOpenedWithNoConnectionSaysSoAndLoadsOnceItIsBack() async throws {
        var up = false
        let harness = Harness(pageHost: linkHost { up })
        defer { harness.pane.pages.takeDown() }
        await harness.typing()
        harness.transport.closes.last?("reset")

        try openLink(in: harness)
        let refused = try #require(harness.pane.pages.covering)
        #expect(refused.overlay.loadError == "the connection to the host is lost")

        up = true
        harness.pane.connected()
        harness.clock.fire(1)
        await settle()
        harness.connect()
        #expect(harness.pane.pages.covering.map { $0 !== refused } == true)
        #expect(harness.pane.pages.covering?.overlay.loadError != refused.overlay.loadError)
    }

    @Test func aSideThatEndsTakesItsLinksPageWithIt() async throws {
        let harness = Harness(panes: 2, showing: 0, pageHost: linkHost())
        defer { harness.pane.pages.takeDown() }
        await harness.typing()
        try openLink(in: harness)
        var left = harness.session
        left.panes.removeFirst()
        harness.lookup = .found(left)

        harness.attach.end(.exit(0))
        await settle()

        #expect(harness.pane.pane.identity == left.panes[0].identity)
        #expect(harness.pane.pages.pages.isEmpty)
        harness.attach.role("leader", 2)
        #expect(harness.pane.pages.pages.isEmpty)
    }
}

@MainActor
func settle() async {
    for _ in 0..<50 { await Task.yield() }
}
