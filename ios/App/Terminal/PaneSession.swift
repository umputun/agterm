import agtermCore
import Foundation
import Observation

/// PaneAttach is what a pane session needs of its attach channel.
@MainActor
protocol PaneAttach: AnyObject {
    func send(_ data: Data)
    func resize(_ grid: PtyGrid)
    func close()
}

extension AttachLink: PaneAttach {}

/// CatalogLookup is what a catalog says of the session: its row, no row, or nothing known.
enum CatalogLookup {
    case found(CatalogSession)
    case missing
    case unknown
}

/// PaneEnvironment is the host connection a pane session runs over.
struct PaneEnvironment {
    /// attach opens a pane attach; its callbacks arrive on the main actor in order.
    var attach: @MainActor (_ argv: [String], _ grid: PtyGrid, _ output: @escaping @MainActor (Data) -> Void,
                            _ end: @escaping @MainActor (AttachEnd) -> Void) -> PaneAttach
    var transport: RemotePresentationTransport
    /// lookup reads the session's catalog row; `fresh` waits for a snapshot taken after the call.
    var lookup: @MainActor (_ fresh: Bool) async -> CatalogLookup
    var connected: @MainActor () -> Bool
    var sleep: RemoteCatalogClient.Sleep
    var now: @MainActor () -> Date = { Date() }
    /// shows tells the host which pane the phone shows, nil once it leaves, so the host keeps agent questions there;
    /// `acknowledged` reports whether the host's last answer for that pane did.
    var shows: @MainActor (_ pane: UUID?, _ acknowledged: @escaping @MainActor (Bool) -> Void) -> Void = { _, acknowledged in
        acknowledged(true)
    }
    /// presenceCleared waits for the host to answer every `shows(nil)` sent so far.
    var presenceCleared: @MainActor () async -> Void = {}
    /// pageHost serves handed-over pages' channels and forwards; nil refuses pages that need either.
    var pageHost: PageHost?
    /// keepsHostSize is read before each attach.
    var keepsHostSize: @MainActor () -> Bool = { false }
    /// hostGrid is nil when the read failed.
    var hostGrid: @MainActor (CatalogPane) async -> PtyGrid? = { _ in nil }
}

/// PaneSession is one pane of a session shown on the phone: its presentation stream, its attach, its lead and what
/// the screen shows of them. The phone claims the pane only on a host that agreed to send it no overlay or pick.
@MainActor
@Observable
final class PaneSession {
    enum Phase: Equatable {
        case opening
        case live
        /// takenBack is a Mac leading the pane; it stays until Take back.
        case takenBack
        case reconnecting
        /// sizeUnread waits for Retry or Open at phone size after a claiming size read failed on a pane the catalog
        /// still lists; nothing was claimed.
        case sizeUnread
        case needsUpdate
        case gone
        /// unknown is an attach that exited, or a claiming size read that failed, while the catalog could not be read, so
        /// gone and lost cannot be told apart.
        case unknown
        case failed(String)
        case closed
    }

    /// Host is where the session runs.
    struct Host {
        let name: String
        let address: String
    }

    static let quiet: TimeInterval = 0.5
    /// openDeadline bounds a first open; past it the session goes back to the list with the reason.
    static let openDeadline: TimeInterval = 10
    /// returnGap parts Send's Return from its paste: some TUIs read a Return within 120 ms of a typing burst as a newline.
    static let returnGap: TimeInterval = 0.3

    let sessionID: UUID
    let window: UUID?
    let host: Host
    let screen = TerminalScreen()
    private(set) var phase = Phase.opening
    private(set) var name: String
    private(set) var panes: [CatalogPane]
    private(set) var pane: CatalogPane
    private(set) var axis: String?
    private(set) var status: PresentationStatus?
    /// reachedLive is whether the pane was ever live since it was opened from the list.
    private(set) var reachedLive = false
    /// ask is the host's ask shown over the pane; typing waits until it is taken down.
    private(set) var ask: PaneAsk?
    private var pendingReturn: Task<Void, Never>?
    /// sessionHud is the session's one HUD slot as the host last published it; `hud` is the part the shown pane gets until it is gone.
    private var sessionHud: PresentationHud?
    var hud: PresentationHud? {
        guard phase != .gone, let sessionHud, sessionHud.pane == nil || sessionHud.pane == .identity(pane.identity) else {
            return nil
        }
        return sessionHud
    }
    /// pageInput is whether a page over the pane takes touches and keys: the phone leads the pane and no ask covers it.
    private(set) var pageInput = false
    @ObservationIgnored private(set) lazy var pages = PanePages(session: sessionID, environment: pageEnvironment())

    @ObservationIgnored private let env: PaneEnvironment
    @ObservationIgnored private var client: RemotePresentationClient?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var agreed = false
    @ObservationIgnored private var attach: PaneAttach?
    @ObservationIgnored private var tracker: LeadTracker?
    @ObservationIgnored private var attachCount = 0
    // the shown pane's siblings as the attach started: a catalog applied before its exit is judged may already list a
    // pane that replaced it
    @ObservationIgnored private var attachSiblings: Set<UUID> = []
    @ObservationIgnored private var withdrawing = false
    private var replacingDrop = false
    @ObservationIgnored private var quietWait: Task<Void, Never>?
    @ObservationIgnored private var awaitingOutput = false
    /// ready is the leading attach having shown output or stayed quiet past `quiet`, whether or not a card covers it.
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var openedInAlternate = false
    @ObservationIgnored private var repaired = false
    @ObservationIgnored private var reclaim: String?
    /// claiming makes the next attach claim the pane: an open from the list, Take back, a split switch or a Retry, and
    /// never a reconnect, which only reclaims.
    @ObservationIgnored private var claiming = false
    @ObservationIgnored private var deadline = 0
    /// answered is a role report since the last deadline was armed.
    @ObservationIgnored private var answered = false
    /// judging holds attaches while an exit waits for the catalog that decides it.
    @ObservationIgnored private var judging = false
    /// intent is bumped by close and a split switch, so a switch finishing its leave opens nothing a later one replaced.
    @ObservationIgnored private var intent = 0
    /// closing is set before Close's leave, so nothing that waited on the same leave starts the session again.
    @ObservationIgnored private var closing = false
    /// backgrounded is a pane a background leave stopped, the only kind `resume` starts: one never opened or
    /// mid-switch has an open of its own coming that claims the pane.
    @ObservationIgnored private var backgrounded = false
    /// resumeClaim and resumeReclaim are what the attach after a return to the foreground asks for.
    @ObservationIgnored private var resumeClaim = false
    @ObservationIgnored private var resumeReclaim: String?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var grid: PtyGrid?
    /// fixed is the host's size the attach keeps in place of `grid`; layout never resizes it.
    private(set) var fixed: PtyGrid?
    /// phoneSize, from Open at phone size, lasts until the next open or pane change.
    @ObservationIgnored private var phoneSize = false
    /// sizing fences the host read in flight.
    @ObservationIgnored private var sizing: Int?
    @ObservationIgnored private var sizeReads = 0
    private var leaving: Task<Void, Never>?
    @ObservationIgnored private var sent: Set<PresentationClearReason> = []
    /// askCount fences an ask's expiry against the ask that replaced it.
    @ObservationIgnored private var askCount = 0
    @ObservationIgnored private var hudExpiry: Task<Void, Never>?
    /// acknowledged is the pane the host confirmed the phone shows; typing waits for it, or a key such as Esc could
    /// reach an agent whose question the host still holds for the list.
    @ObservationIgnored private var acknowledged: UUID?
    /// presences counts shows and leaves, so an answer for a presence the pane has since left changes nothing.
    @ObservationIgnored private var presences = 0

    /// init shows `showing` when it names a running pane, else the pane the session's status came from.
    init(session: CatalogSession, window: UUID?, host: Host, environment: PaneEnvironment, showing: UUID? = nil) {
        sessionID = session.id
        self.window = window
        self.host = host
        env = environment
        name = session.fields.name
        panes = session.panes
        let asking = showing ?? session.fields.status?.pane.identity
        let running = session.panes.filter { $0.held != true }
        pane = running.first { $0.identity == asking } ?? running.first ?? session.panes[0]
        axis = session.fields.axis
        screen.sleep = environment.sleep
        screen.restyled = { [weak self] in self?.retheme() }
    }

    /// retheme gives the pane's pages, hidden ones included, the terminal's new look; a file page reloads for it, so
    /// only a live pane does it, and a page built later takes the look at creation.
    private func retheme() {
        guard phase == .live else { return }
        for page in pages.pages {
            let theme = screen.pageTheme(background: page.backgroundColor)
            page.view?.webView.overrideUserInterfaceStyle = theme.dark ? .dark : .light
            page.view?.applyTheme(theme)
            page.files?.applyTheme(theme)
        }
    }

    /// asking is the pane the session's status came from, for the split switch's mark.
    var asking: UUID? {
        guard let status, status.status != .idle else { return nil }
        return status.pane?.identity
    }

    /// reconnecting keeps the banner through a leader report until there is a replacement screen.
    var reconnecting: Bool { replacingDrop && (phase == .opening || phase == .reconnecting || phase == .live && screen.awaitingSnapshot) }

    var showsOpeningIndicator: Bool {
        !reconnecting && (phase == .opening || phase == .reconnecting || phase == .live && (screen.opening || screen.awaitingSnapshot))
    }

    /// inputOpen is whether typing reaches the pane.
    var inputOpen: Bool { screen.open }

    var isLeaving: Bool { leaving != nil }

    var sending: Bool { pendingReturn != nil }

    /// send pastes `text`, then presses Return after `returnGap` unless input closed or the lead was regained meanwhile.
    func send(_ text: String, to identity: UUID) -> PasteOutcome {
        guard !sending, identity == pane.identity, typable, screen.open else { return .closed }
        let outcome = screen.input.paste(text)
        guard outcome == .sent else { return outcome }
        let count = attachCount
        let sleep = env.sleep
        pendingReturn = Task { [weak self] in
            await sleep(Self.returnGap)
            guard let self, !Task.isCancelled else { return }
            defer { cancelReturn() }
            guard count == attachCount, pane.identity == identity, typable else { return }
            screen.input.key(.enter)
        }
        return .sent
    }

    private func cancelReturn() {
        pendingReturn?.cancel()
        pendingReturn = nil
    }

    /// resizable is whether the phone leads at its own size, with a snapshot in place and no ask over the pane.
    var resizable: Bool { leadsShownPane && ask == nil && fixed == nil && !screen.awaitingSnapshot }

    /// open shows the pane from the list or the split switch: the stream starts and its first attach claims the pane.
    func open() {
        guard client == nil, leaving == nil, !closing else { return }
        phoneSize = false
        phase = .opening
        claiming = true
        reclaim = nil
        armDeadline()
        start()
    }

    /// start runs the presentation stream; the attach follows the host's agreement.
    private func start() {
        backgrounded = false
        show(pane.identity)
        judging = false
        repaired = false
        failures = 0
        sent = []
        let argv = (try? RemoteSession.presentCommand(host: host.address, session: sessionID.uuidString)) ?? []
        let client = RemotePresentationClient(argv: argv, presentationVersion: PresentationCodec.version, transport: env.transport,
                                              effects: effects(), activeMirror: true, kinds: PresentationHub.phoneKinds,
                                              device: .iphone)
        self.client = client
        client.start()
        ticker = Task { [weak self, env] in
            while !Task.isCancelled {
                await env.sleep(1)
                self?.client?.tick()
            }
        }
    }

    /// armDeadline bounds the attempt just asked for until its first role report, through any reconnect on the way; a
    /// later open, Take back or Retry has its own.
    private func armDeadline() {
        deadline += 1
        answered = false
        let armed = deadline
        Task { [weak self, env] in
            await env.sleep(Self.openDeadline)
            guard let self, armed == deadline, !answered, leaving == nil, phase == .opening || phase == .reconnecting else { return }
            guard reachedLive else {
                await leave()
                phase = .failed("\(host.name) did not open \(name) in time.")
                return
            }
            endAttach()
            phase = .failed("\(host.name) did not give \(name) back in time.")
        }
    }

    /// grid takes the size the laid-out pane fits; before an attach at phone size it is the pty's first size, and a kept
    /// host size ignores it.
    func grid(cols: Int, rows: Int) {
        let next = PtyGrid(cols: cols, rows: rows)
        guard next != grid else { return }
        grid = next
        guard let attach else {
            if fixed == nil { screen.refit(cols: cols, rows: rows) }
            return startAttach()
        }
        guard fixed == nil else { return }
        screen.resize(cols: cols, rows: rows)
        attach.resize(next)
    }

    /// connected follows the host link coming back, so the stream does not wait out its backoff.
    func connected() {
        client?.retryNow()
    }

    /// takeBack claims the pane again after a Mac took it.
    func takeBack() {
        guard phase == .takenBack, leaving == nil else { return }
        phase = .opening
        armDeadline()
        claiming = true
        reclaim = nil
        guard client != nil else { return start() }
        endAttach()
        replacingDrop = !agreed
        startAttach()
    }

    /// retry tries again after a refusal or an exit the catalog could not judge.
    func retry() {
        switch phase {
        case .unknown:
            armDeadline()
            judge(reclaim: reclaim)
        case .failed:
            phase = .opening
            claiming = true
            reclaim = nil
            armDeadline()
            startAttach()
        default: break
        }
    }

    /// retrySize reads the host's size again, keeping the pending claim.
    func retrySize() {
        guard phase == .sizeUnread, leaving == nil else { return }
        phase = .opening
        armDeadline()
        startAttach()
    }

    /// openAtPhoneSize attaches fitted to the phone for the rest of this open.
    func openAtPhoneSize() {
        guard phase == .sizeUnread, leaving == nil else { return }
        phoneSize = true
        retrySize()
    }

    /// catalog takes the session's newest catalog row.
    func catalog(_ session: CatalogSession) {
        name = session.fields.name
        axis = session.fields.axis
        panes = session.panes
    }

    /// switchPane leaves the shown pane and opens the other one. A target that stopped or went away during the leave
    /// keeps the shown pane selected, attached without a claim: it was just left.
    func switchPane(to identity: UUID) async {
        guard identity != pane.identity, runningPane(identity) != nil else { return }
        intent += 1
        let mine = intent
        await leave()
        guard mine == intent else { return }
        if let next = runningPane(identity) {
            select(next)
            return open()
        }
        guard runningPane(pane.identity) != nil else {
            phase = .gone
            return
        }
        phase = .opening
        claiming = false
        reclaim = nil
        armDeadline()
        start()
    }

    private func runningPane(_ identity: UUID) -> CatalogPane? {
        panes.first { $0.identity == identity && $0.held != true }
    }

    /// resume runs the stream of a pane a background leave stopped again after the app came back, once a leave still
    /// running has ended, unless the pane was left, switched or closed meanwhile. A pane that led reclaims with the
    /// attach that led, so only a Mac used meanwhile keeps it; Taken back stays until Take back.
    func resume() async {
        let mine = intent
        await leaving?.value
        guard backgrounded, mine == intent, client == nil, !closing, phase != .gone, phase != .needsUpdate else { return }
        if phase == .live || phase == .reconnecting {
            replacingDrop = true
            phase = .reconnecting
        }
        if phase == .opening || phase == .reconnecting && !answered { armDeadline() }
        claiming = resumeClaim
        reclaim = resumeReclaim
        start()
    }

    /// close leaves for good.
    func close() async {
        intent += 1
        closing = true
        await leave()
        phase = .closed
    }

    /// leaveForBackground leaves, and drops a split switch or a resume waiting on a leave, so neither starts the pane
    /// after the app left; `resume` shows the split that was left.
    func leaveForBackground() async {
        intent += 1
        backgrounded = true
        await leave()
    }

    /// leave hands nothing to the Mac: the daemon reports the pane unowned, a Mac attached to it takes it without a
    /// claim, and the phone's next reclaim takes it back unless the pane was typed or pasted into on the Mac meanwhile,
    /// or clicked in a program that takes the mouse.
    private func leave() async {
        if let leaving { return await leaving.value }
        acknowledged = nil
        presences += 1
        env.shows(nil) { _ in }
        let task = Task { await self.runLeave() }
        leaving = task
        await task.value
    }

    /// left waits for the host to hear that the phone left the pane and to take what was typed on its reviews, for a
    /// caller about to close the link.
    func left() async {
        await env.presenceCleared()
        await pages.saved()
    }

    private func runLeave() async {
        deadline += 1
        resumeClaim = claiming
        resumeReclaim = tracker?.state.reclaimAfterDrop ?? reclaim
        closeInput()
        withdrawing = true
        client?.refreshLeads()
        dropAsk(refuse: true)
        showHud(nil)
        endAttach()
        client?.stop()
        client = nil
        pages.takeDown()
        ticker?.cancel()
        ticker = nil
        agreed = false
        withdrawing = false
        judging = false
        leaving = nil
    }

    private func effects() -> RemotePresentationEffects {
        RemotePresentationEffects(
            status: { [weak self] in self?.update($0) },
            snapshotStatus: { [weak self] in self?.update($0) },
            hud: { [weak self] in self?.showHud($0) }, notify: { _ in },
            connection: { [weak self] in self?.presentation($0) },
            appearance: { [screen] in screen.appearance = $0 },
            askRequest: { [weak self] in self?.offered($0) ?? false },
            askDismiss: { [weak self] in self?.dismissed($0) },
            pageRequest: { [weak self] page in
                guard let self else { return RemotePresentationClient.pagesUnsupported }
                // a refusal ends the page on the origin: a lead lost meanwhile keeps it without input for the origin's
                // move, and one offered during a leave is left to the owner loss the stopping stream brings
                guard agreed else { return "the phone left this pane" }
                guard !withdrawing, leaving == nil else { return nil }
                return pages.request(page, shownPane: pane.identity)
            },
            pageClose: { [weak self] in self?.pages.closeFromOrigin($0) },
            pageCommand: { [weak self] in self?.pages.command($0) },
            leads: { [weak self] in self?.leads() ?? [] },
            ended: { [weak self] in self?.sessionEnded() },
            warn: { _ in })
    }

    private func pageEnvironment() -> PageEnvironment {
        PageEnvironment(
            address: host.address, link: env.pageHost,
            answer: { [weak self] in self?.client?.answer($0) },
            interactive: { [weak self] in self?.pageInput ?? false },
            covered: { [weak self] in self?.syncInput() },
            build: { [screen] overlay, sink, background, replica in
                let theme = screen.pageTheme(background: background)
                let view = HtmlOverlayPage(overlay: overlay, sink: sink, backgroundColor: background, theme: theme,
                                           browser: PhoneBrowser(), sharing: PhoneSharing(),
                                           storage: PhoneBrowserStore.storage(persistent: overlay.persistent), replica: replica)
                view.webView.overrideUserInterfaceStyle = theme.dark ? .dark : .light
                return view
            })
    }

    private func syncPageInput() {
        let open = leadsShownPane && ask == nil
        guard open != pageInput else { return }
        pageInput = open
        pages.interactiveChanged(open)
    }

    /// update takes a status; a new one is cleared by typing again.
    private func update(_ next: PresentationStatus?) {
        if next != status { sent = sent.intersection([.select]) }
        status = next
    }

    private func leads() -> Set<UUID> {
        guard agreed, !withdrawing, attach != nil, tracker?.role == .leader else { return [] }
        return [pane.identity]
    }

    /// leadsShownPane is whether the phone leads the shown pane over an agreed stream, which an ask and its answer need.
    private var leadsShownPane: Bool {
        agreed && !withdrawing && leaving == nil && attach != nil && tracker?.role == .leader && phase == .live
    }

    /// offered shows an ask for the shown pane or the whole session while the phone leads it, in place of any shown.
    private func offered(_ request: PresentationAsk) -> Bool {
        guard leadsShownPane, request.pane == nil || request.pane == .identity(pane.identity) else { return false }
        askCount += 1
        ask = PaneAsk(request, now: env.now())
        syncInput()
        if let remaining = request.remaining {
            let count = askCount
            Task { [weak self, env] in
                await env.sleep(remaining)
                guard let self, count == askCount else { return }
                dropAsk(refuse: false)
                syncInput()
            }
        }
        return true
    }

    /// showHud keeps the origin's HUD for what is left of its time there, never its configured time again.
    private func showHud(_ next: PresentationHud?) {
        hudExpiry?.cancel()
        hudExpiry = nil
        guard agreed, let next, next.remaining != 0 else {
            sessionHud = nil
            return
        }
        sessionHud = next
        guard let remaining = next.remaining else { return }
        let sleep = env.sleep
        hudExpiry = Task { [weak self] in
            await sleep(remaining)
            guard !Task.isCancelled else { return }
            self?.sessionHud = nil
        }
    }

    private func dismissed(_ ref: PresentationAskRef) {
        guard let ask, ask.matches(ref) else { return }
        dropAsk(refuse: false)
        syncInput()
    }

    /// answer sends the card's answer for the button at `index` while the card is the one shown and the phone still
    /// leads; the card stays as sent until the host takes it down.
    func answer(_ card: PaneAsk, buttonAt index: Int) {
        guard card === ask, leadsShownPane, let answer = card.answer(buttonAt: index, now: env.now()) else { return }
        client?.answer(.askResolve(answer))
    }

    /// dropAsk takes the card down; with `refuse` an unanswered one goes back to the host, which places it again.
    private func dropAsk(refuse: Bool) {
        guard let ask else { return }
        askCount += 1
        self.ask = nil
        if refuse, !ask.sent { client?.answer(.askRejected(ask.ref)) }
    }

    /// typable is the leading attach ready and live on a pane the host knows is shown, with no card or page over it and
    /// no leave under way.
    private var typable: Bool {
        ready && ask == nil && pages.covering == nil && phase == .live && tracker?.role == .leader && leaving == nil && attach != nil
            && acknowledged == pane.identity
    }

    private func show(_ identity: UUID) {
        presences += 1
        let mine = presences
        env.shows(identity) { [weak self] kept in
            guard let self, mine == presences, pane.identity == identity else { return }
            acknowledged = kept ? identity : nil
            syncInput()
        }
    }

    /// syncInput opens typing exactly while the pane is typable.
    private func syncInput() {
        repairIfNeeded()
        syncPageInput()
        let open = typable
        guard open != screen.open else { return }
        let count = attachCount
        guard open else {
            cancelReturn()
            screen.closeInput()
            return
        }
        screen.openInput(typed: { [weak self] in self?.typed($0, count) }, gesture: { [weak self] in _ = self?.deliver($0, count) })
    }

    private func presentation(_ state: RemotePresentationConnection) {
        switch state {
        case .connected:
            agreed = client?.originSupports(PresentationHub.asksOnlyKind) == true
            guard agreed else {
                endAttach()
                phase = .needsUpdate
                return
            }
            client?.refreshLeads()
            if attach == nil, phase == .opening || phase == .reconnecting { startAttach() }
            repairIfNeeded()
            // the stream can drop alone, and a lead kept through it gets no new role report
            if phase == .live, tracker?.role == .leader { pages.reopenLink(pane: pane.identity) }
        case .unsupported:
            agreed = false
            dropAsk(refuse: false)
            showHud(nil)
            pages.takeDown()
            endAttach()
            phase = .needsUpdate
        default:
            if sizing != nil || screen.awaitingSnapshot { replacingDrop = true }
            agreed = false
            dropAsk(refuse: false)
            showHud(nil)
            pages.takeDown()
            syncInput()
        }
    }

    private var attachable: Bool {
        agreed && attach == nil && sizing == nil && leaving == nil && !judging && [.opening, .reconnecting, .live].contains(phase)
    }

    private func startAttach() {
        guard let grid, attachable else { return }
        attachSiblings = Set(panes.map(\.identity)).subtracting([pane.identity])
        guard env.keepsHostSize(), !phoneSize else {
            fixed = nil
            return attachPane(at: grid)
        }
        sizeReads += 1
        let read = sizeReads
        sizing = read
        // a repair or reattach from a live pane waits here with no attach, which only a reconnect restarts
        if phase == .live { phase = .reconnecting }
        Task { [weak self, env, pane] in
            let host = await env.hostGrid(pane)
            guard let self, sizing == read else { return }
            sizing = nil
            guard attachable else { return }
            guard let host else {
                if phase == .reconnecting { replacingDrop = true }
                return judge(reclaim: reclaim, sizeRead: true)
            }
            fixed = host
            attachPane(at: host)
        }
    }

    private func attachPane(at grid: PtyGrid) {
        let lead = ZmxLeadAttachment(claim: claiming && reclaim == nil, reclaim: reclaim)
        claiming = false
        guard let argv = try? RemoteSession.attachCommand(host: host.address, endpoint: pane.endpoint, daemon: pane.daemon, lead: lead) else {
            phase = .failed("this pane cannot be attached")
            return
        }
        attachCount += 1
        let count = attachCount
        tracker = LeadTracker(attachment: lead)
        closeInput()
        screen.replies = nil
        screen.titles = { [weak self] in self?.title($0, count) }
        let firstOpen = phase == .opening && (!reachedLive || screen.opening)
        screen.prepare(cols: grid.cols, rows: grid.rows, firstOpen: firstOpen)
        attach = env.attach(argv, grid, { [weak self] in self?.output($0, count) }, { [weak self] in self?.ended($0, count) })
    }

    /// endAttach drops the attach and reports the lead gone, so a replacement reports it afresh.
    private func endAttach(_ end: TerminalScreen.AttachEnd = .leave) {
        replacingDrop = end == .drop
        quietWait?.cancel()
        quietWait = nil
        sizing = nil
        judging = false
        closeInput()
        screen.replies = nil
        screen.abandon(end)
        if fixed == nil, let grid { screen.refit(cols: grid.cols, rows: grid.rows) }
        attachCount += 1
        attach?.close()
        attach = nil
        tracker = nil
        client?.refreshLeads()
        dropAsk(refuse: true)
    }

    private func title(_ text: String, _ count: Int) {
        guard count == attachCount, var tracker else { return }
        let change = tracker.apply(title: text)
        self.tracker = tracker
        if case .role = change {
            answered = true
            screen.attached()
            quietWait?.cancel()
            quietWait = Task { [weak self, env] in
                await env.sleep(Self.quiet)
                guard !Task.isCancelled, let self, count == attachCount, leaving == nil else { return }
                if self.tracker?.role == .leader {
                    becameReady()
                } else {
                    screen.adopt()
                }
            }
        }
        switch change {
        case .none:
            return
        case .regained:
            cancelReturn()
            let was = withdrawing
            withdrawing = true
            client?.refreshLeads()
            dropAsk(refuse: true)
            withdrawing = was
            client?.refreshLeads()
            syncInput()
        case .role(.leader):
            becameLeader()
        case .role:
            lostLead()
        }
    }

    private func becameLeader() {
        failures = 0
        screen.replies = { [weak self] in self?.attach?.send($0) }
        client?.refreshLeads()
        guard leaving == nil else { return }
        phase = .live
        reachedLive = true
        retheme()
        pages.reopenLink(pane: pane.identity)
        syncPageInput()
        awaitingOutput = true
        openedInAlternate = false
    }

    /// lostLead closes input and shows the pane taken back, unless the phone is leaving it.
    private func lostLead() {
        closeInput()
        screen.replies = nil
        client?.refreshLeads()
        dropAsk(refuse: true)
        guard leaving == nil else { return }
        phase = .takenBack
        syncPageInput()
    }

    private func output(_ data: Data, _ count: Int) {
        guard count == attachCount else { return }
        let waited = awaitingOutput
        let snapshot = tracker?.role == nil || awaitingOutput && !openedInAlternate
        screen.feed(data, onAlternate: snapshot ? { [weak self] in self?.openedInAlternate = true } : nil)
        guard count == attachCount else { return }
        if awaitingOutput {
            if screen.receivingAlternate { openedInAlternate = true }
            if waited, !screen.awaitingSnapshot { becameReady() }
        } else {
            repairIfNeeded()
        }
    }

    private func repairIfNeeded() {
        if ready, leadsShownPane, ask == nil, pages.pages.isEmpty, openedInAlternate,
           !screen.terminal.alternateScreen, !repaired, let tracker {
            // an attach taken on the alternate screen lacks the primary one; once, without a claim, so a Mac that
            // took the pane meanwhile keeps it
            repaired = true
            endAttach(.repair)
            reclaim = tracker.attachment.nonce
            startAttach()
        }
    }

    /// becameReady records the leading attach ready for typing, once per attach, and lets the gate open it.
    private func becameReady() {
        guard awaitingOutput, tracker?.role == .leader, leaving == nil else { return }
        awaitingOutput = false
        ready = true
        screen.adopt()
        clearStatus(.select)
        syncInput()
    }

    private func typed(_ data: Data, _ count: Int) {
        guard deliver(data, count) else { return }
        switch data {
        case Data([0x03]): clearStatus(.interrupt, again: true)
        case Data([0x0D]): clearStatus(.submit)
        default: clearStatus(.key)
        }
    }

    private func deliver(_ data: Data, _ count: Int) -> Bool {
        // an event already under way when input closed, or delivered to an attach since replaced, reaches nothing
        guard typable, count == attachCount else { return false }
        attach?.send(data)
        return true
    }

    /// clearStatus lets the host's reset rule decide on the status, once per reason for each open unless `again`.
    private func clearStatus(_ reason: PresentationClearReason, again: Bool = false) {
        guard again || sent.insert(reason).inserted else { return }
        let pane: PresentationPane? = reason == .select ? nil : .identity(pane.identity)
        client?.answer(.statusClear(PresentationStatusClear(reason: reason, pane: pane)))
    }

    private func closeInput() {
        awaitingOutput = false
        ready = false
        cancelReturn()
        screen.closeInput()
        syncPageInput()
    }

    private func ended(_ end: AttachEnd, _ count: Int) {
        guard count == attachCount else { return }
        repaired = false
        let dropped = tracker?.state.reclaimAfterDrop
        attach = nil
        switch end {
        case .refused: endAttach()
        case .exit, .lost: endAttach(leaving == nil ? .drop : .leave)
        }
        guard leaving == nil else { return }
        switch end {
        case .refused(let reason):
            phase = .failed(reason)
        case .exit:
            phase = .reconnecting
            judge(reclaim: dropped)
        case .lost:
            reclaim = dropped
            phase = .reconnecting
            retryAttach()
        }
    }

    /// retryAttach attaches again over a connection still up, backing off; a lost connection waits for the next one
    /// and the host's agreement over it.
    private func retryAttach() {
        guard env.connected() else { return }
        failures += 1
        let count = attachCount
        Task { [weak self, env, failures] in
            await env.sleep(RemoteRetryBackoff.delay(afterFailures: failures))
            guard let self, count == attachCount, phase == .reconnecting, env.connected() else { return }
            startAttach()
        }
    }

    /// judge holds attaches until the exit, or the failed size read, is decided.
    private func judge(reclaim: String?, sizeRead: Bool = false) {
        judging = true
        let count = attachCount
        let identity = pane.identity
        Task { await judgeExit(reclaim: reclaim, count: count, identity: identity, sizeRead: sizeRead) }
    }

    /// judgeExit tells a pane that is gone from one whose attach only ended, by the exact pane and daemon in a catalog
    /// read after the exit; a held pane or an ended session is gone. A size read that failed on a pane still there, or
    /// undecided, shows a card to a claim and retries a reattach, as a lost attach does.
    private func judgeExit(reclaim: String?, count: Int, identity: UUID, sizeRead: Bool) async {
        let lookup = await env.lookup(true)
        guard count == attachCount, identity == pane.identity else { return }
        judging = false
        guard leaving == nil, [.opening, .reconnecting, .unknown].contains(phase) else { return }
        switch lookup {
        case .unknown:
            self.reclaim = reclaim
            guard !sizeRead || claiming else {
                replacingDrop = true
                phase = .reconnecting
                return retryAttach()
            }
            phase = .unknown
        case .missing:
            phase = .gone
        case .found(let session):
            catalog(session)
            guard session.fields.lifecycle != .ended else {
                phase = .gone
                return
            }
            guard let same = session.panes.first(where: { $0.identity == pane.identity }) else {
                showSibling()
                return
            }
            guard same.daemon == pane.daemon, same.held != true else {
                phase = .gone
                return
            }
            // a restarted server can keep the daemon under a new zmx path
            pane = same
            self.reclaim = reclaim
            guard sizeRead else {
                phase = claiming ? .opening : .reconnecting
                return startAttach()
            }
            guard claiming else {
                replacingDrop = true
                phase = .reconnecting
                return retryAttach()
            }
            phase = .sizeUnread
        }
    }

    /// showSibling attaches a running pane that was the shown pane's sibling when its attach started, claiming nothing so
    /// whoever leads it keeps it; with none, the session is gone.
    private func showSibling() {
        guard let sibling = panes.first(where: { attachSiblings.contains($0.identity) && $0.held != true }) else {
            phase = .gone
            return
        }
        pages.dropLink(pane: pane.identity)
        select(sibling)
        show(sibling.identity)
        phoneSize = false
        claiming = false
        reclaim = nil
        replacingDrop = true
        phase = .reconnecting
        startAttach()
    }

    /// select makes `next` the shown pane, so no card or wait shows the last pane's output under its name.
    private func select(_ next: CatalogPane) {
        pane = next
        if let grid { screen.reset(cols: grid.cols, rows: grid.rows) }
    }

    private func sessionEnded() {
        showHud(nil)
        dropAsk(refuse: false)
        endAttach()
        pages.takeDown()
        client = nil
        ticker?.cancel()
        phase = .gone
    }
}

extension PaneSession: Hashable {
    nonisolated static func == (lhs: PaneSession, rhs: PaneSession) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// Once hands its waiter the first value it is fired with; later ones are dropped.
@MainActor
final class Once<Value: Sendable> {
    private var value: Value?
    private var fired = false
    private var waiter: CheckedContinuation<Value?, Never>?

    func fire(_ value: Value?) {
        guard !fired else { return }
        fired = true
        self.value = value
        waiter?.resume(returning: value)
        waiter = nil
    }

    @discardableResult
    func wait() async -> Value? {
        guard !fired else { return value }
        return await withCheckedContinuation { waiter = $0 }
    }
}
