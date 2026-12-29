import agtermCore
import Foundation
import Observation
import os

/// PhonePage is one page an origin handed the phone, or a link opened here: the model value its web view reports into, the
/// replica record the origin is answered from, and the channel it fetches through.
@MainActor
@Observable
final class PhonePage: Identifiable {
    let id: UUID
    /// pane is true for a page of the shown pane, false for one of the whole session.
    let pane: Bool
    /// order is when the page opened among the pane's pages: a newer page draws above an older one.
    let order: Int
    fileprivate(set) var overlay: HtmlOverlay
    fileprivate(set) var hidden = false
    /// slot names what the page belongs to where two could share a name.
    var slot: String { record == nil ? "Link" : pane ? "Pane" : "Session" }
    /// record is nil for a link opened on the phone, which the origin does not know of.
    @ObservationIgnored fileprivate var record: ReplicaPage?
    fileprivate(set) var view: HtmlOverlayPage?
    /// files is the page of a folder, whose picked file has a web view of its own; `view` is then its review's page.
    fileprivate(set) var files: PhoneFiles?
    @ObservationIgnored fileprivate var channel: PageServeClient?
    @ObservationIgnored fileprivate var review: ReviewReplica?
    /// cutShort is a channel lost while the page loaded: WebKit still reports it loaded, without the files it missed.
    @ObservationIgnored fileprivate var cutShort = false
    @ObservationIgnored fileprivate var forward: PhoneForward?
    /// upgrading is a key upgrade already asked for, so the refusals of a page's other connections ask nothing more.
    @ObservationIgnored fileprivate var upgrading = false
    @ObservationIgnored fileprivate(set) var backgroundColor: String?

    fileprivate init(overlay: HtmlOverlay, pane: Bool, order: Int, record: ReplicaPage?) {
        id = overlay.id
        self.overlay = overlay
        self.pane = pane
        self.order = order
        self.record = record
    }
}

/// PageHost is what pages need from the host link: page channels, loopback forwards, and the key upgrade a forward the
/// host refuses needs.
struct PageHost {
    var channel: @MainActor (_ argv: [String]) -> PageServeTransport
    var forward: @MainActor (_ page: ForwardedPage, _ onRefused: @escaping @Sendable () -> Void) -> PhoneForward?
    var upgradeKey: @MainActor () async -> HostLink.KeyUpgrade
    var connected: @MainActor () -> Bool = { true }
}

/// PageEnvironment is what the page model needs from the pane and its host link.
struct PageEnvironment {
    /// address is the host the page-serve command runs against.
    var address: String
    /// link serves the pages' channels and forwards; nil refuses a page that needs either.
    var link: PageHost?
    /// answer sends one frame on the presentation stream; a page session has none and reads only its page's close.
    var answer: @MainActor (PresentationFrame.Body) -> Void
    /// ownSession is a page session's page: it reloads and navigates only here, as each Mac showing it does, and a lost
    /// channel leaves it on screen for `rejoin`.
    var ownSession = false
    /// ownCommandsLocal keeps an own page's reload and navigation here; a sidebar panel's go to the Mac instead, which
    /// reloads its file there and refuses navigation.
    var ownCommandsLocal = true
    /// interactive is whether a page takes input: the phone leads the shown pane with nothing over it, or a page session
    /// shows its page, with or without a connection.
    var interactive: @MainActor () -> Bool
    /// refused hears why the host refused a request the page sent there.
    var refused: @MainActor (_ reason: String) -> Void = { _ in }
    /// covered reports a change in what covers the terminal, so its input gate is checked again.
    var covered: @MainActor () -> Void
    var build: @MainActor (_ overlay: HtmlOverlay, _ sink: any HtmlPageSink, _ backgroundColor: String?,
                           _ replica: HtmlReplicaLink?) -> HtmlOverlayPage
}

/// PanePages holds the pages an origin handed the phone for the shown pane and for the whole session, plus one a link
/// opened here, which the origin never hears of. It answers the origin for its own as the Mac's viewer does: every page state stamped with its offer and the last request applied, one
/// result per text action, and a close told apart from a lost channel. Taking the pages down for a leave tells nothing.
@MainActor
@Observable
final class PanePages {
    private static let logger = Logger(subsystem: "com.umputun.agterm.ios", category: "pages")

    private struct Link {
        let page: ForwardedPage
        let address: URL
        let pane: UUID
        var hidden = false
    }

    private(set) var pages: [PhonePage] = []
    @ObservationIgnored private let env: PageEnvironment
    @ObservationIgnored private let session: UUID
    @ObservationIgnored private var opened = 0
    @ObservationIgnored private var pendingStates: Set<UUID> = []
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var pendingApply: Set<UUID> = []
    @ObservationIgnored private var applyScheduled = false
    /// link is the link open over `pane`, kept through a lost connection until its page is closed.
    @ObservationIgnored private var link: Link?
    /// lists are the folder pages taken down with their list in front, by the origin's page, until it shows again.
    @ObservationIgnored private var lists: [UUID: PhoneFiles.LeftOff] = [:]
    /// saves are the reviews still sending what was typed on pages already gone.
    @ObservationIgnored private var saves: [UUID: Task<Void, Never>] = [:]
    private static let saveTime: Duration = .seconds(3)

    init(session: UUID, environment: PageEnvironment) {
        self.session = session
        env = environment
    }

    /// covering is the topmost page shown over the terminal, nil when none is.
    var covering: PhonePage? { pages.filter { !$0.hidden }.max { $0.order < $1.order } }

    /// shown is every page in drawing order, the newest last.
    var shown: [PhonePage] { pages.sorted { $0.order < $1.order } }

    /// request shows a page the origin handed over for `shownPane` or the whole session; nil when shown, otherwise the
    /// refusal reason.
    func request(_ page: PresentationPage, shownPane: UUID) -> String? {
        let pane: Bool
        switch page.pane {
        case nil: pane = false
        case .identity(let identity) where identity == shownPane: pane = true
        default: return PaneOverlayError.paneNotVisible
        }
        guard let origin = UUID(uuidString: page.page) else { return "invalid page id" }
        if case .url(let address) = page.source, HtmlSource.isLocalhostName(address) { return "a localhost name needs a forward" }
        guard !pages.contains(where: { $0.pane == pane && $0.record != nil }) else {
            return HtmlOverlayOpenFailure.alreadyOpen.message(pane: pane ? .left : nil)
        }
        var forward: PhoneForward?
        let id = UUID()
        if case .forwarded(let address) = page.source {
            guard let forwarded = ForwardedPage(address) else { return "invalid url" }
            guard let made = self.forward(forwarded, for: id) else { return noForward }
            forward = made
        }
        guard let source = forward.flatMap({ $0.url }).map(HtmlSource.url) ?? AppStore.replicaSource(page.source) else {
            return "invalid url"
        }
        let overlay = AppStore.seeded(HtmlOverlay(source: source, navigation: page.navigation, javascript: page.javascript,
                                                  acceptFiles: page.acceptFiles == true, chromeless: page.chromeless,
                                                  persistent: page.persistent, browse: page.browse, id: id, replicaOf: origin,
                                                  textLog: page.textLog, markdownLinks: page.markdownLinks),
                                      page.textSeed)
        var argv: [String]?
        if page.source.usesChannel {
            guard env.link != nil, let command = try? RemoteSession.pageServeCommand(host: env.address, token: page.token) else {
                return "the origin cannot be reached for this page"
            }
            argv = command
        }
        opened += 1
        let shown = PhonePage(overlay: overlay, pane: pane, order: opened,
                              record: ReplicaPage(session: session, origin: origin, offer: page.offer))
        shown.backgroundColor = page.backgroundColor
        pages.append(shown)
        if let forward {
            shown.forward = forward
            Task { await open(forward, for: shown) }
        } else {
            start(shown, argv: argv)
        }
        // a URL page's first state commits the origin's move here, before anything loads
        changed(shown.id)
        layerChanged()
        return nil
    }

    private var noForward: String {
        env.link?.connected() == false ? "the connection to the host is lost" : "no free local port for the page's forward"
    }

    private func forward(_ page: ForwardedPage, for id: UUID) -> PhoneForward? {
        env.link?.forward(page) { [weak self] in Task { @MainActor [weak self] in self?.refused(id) } }
    }

    /// open shows a link to the host's loopback over `pane` as the Mac shows a clicked one, replacing the last.
    func open(_ target: ForwardedPage, at address: URL, pane: UUID) {
        if let last = pages.first(where: { $0.record == nil }) { remove(last) }
        link = Link(page: target, address: address, pane: pane)
        showLink()
    }

    /// reopenLink brings the link back once `pane` is live again, as the origin does its own pages.
    func reopenLink(pane: UUID) {
        guard link?.pane == pane, !pages.contains(where: { $0.record == nil }) else { return }
        showLink()
    }

    /// dropLink forgets the link of `pane`, which ended, and takes its page down.
    func dropLink(pane: UUID) {
        guard link?.pane == pane else { return }
        link = nil
        if let page = pages.first(where: { $0.record == nil }) { remove(page) }
    }

    private func showLink() {
        guard let link else { return }
        let id = UUID()
        let forward = forward(link.page, for: id)
        opened += 1
        let shown = PhonePage(overlay: HtmlOverlay(source: .url(forward?.url ?? link.address), navigation: true, javascript: true,
                                                   persistent: true, browse: true, clicked: true, id: id),
                              pane: true, order: opened, record: nil)
        shown.hidden = link.hidden
        pages.append(shown)
        if let forward {
            shown.forward = forward
            Task { await open(forward, for: shown) }
        } else {
            let reason = noForward
            update(id) { $0.pinFailure(reason) }
        }
        layerChanged()
    }

    private func start(_ page: PhonePage, argv: [String]?) {
        let channel = argv.map { _ in PageServeClient() }
        page.channel = channel
        let review = page.overlay.source.reviewID == nil ? nil : channel.map(ReviewReplica.init)
        page.review = review
        let replica = channel.map {
            env.ownSession ? Self.currentChannel(of: page, local: env.ownCommandsLocal, refused: env.refused) : HtmlReplicaLink.over($0, review: review)
        }
        if let root = page.overlay.source.folderRoot, let replica {
            let color = page.backgroundColor, build = env.build
            let files = PhoneFiles(page, root: root, link: replica, host: self) { build($0, $1, color, $2) }
            page.files = files
            if review != nil { page.view = build(page.overlay, files, color, replica) }
            files.start(from: page.record.flatMap { lists.removeValue(forKey: $0.origin) })
        } else {
            page.view = env.build(page.overlay, self, page.backgroundColor, replica)
        }
        if env.ownSession, env.ownCommandsLocal {
            let id = page.id
            page.view?.dispatchLocal = { [weak self] data, reply in
                let (value, error) = HtmlOverlayBridge.reply(self?.ownCommand(id, data) ?? ControlResponse(ok: false, error: "page closed"))
                reply(value, error)
            }
        }
        if let channel, let argv { open(channel, argv, for: page) }
    }

    private func open(_ channel: PageServeClient, _ argv: [String], for page: PhonePage) {
        guard let link = env.link else { return }
        let id = page.id
        channel.onClose = { [weak self] in self?.lose(id) }
        channel.start(link.channel(argv))
    }

    /// currentChannel reaches the origin through whichever channel `page` holds when asked, so `rejoin` can replace it
    /// under a loaded page.
    private static func currentChannel(of page: PhonePage, local: Bool, refused: @escaping @MainActor (String) -> Void) -> HtmlReplicaLink {
        let link: @MainActor @Sendable () throws -> HtmlReplicaLink = { [weak page] in
            guard let channel = page?.channel else { throw PageServeClient.Failure.closed }
            return .over(channel)
        }
        return HtmlReplicaLink(ownPageCommandsLocal: local,
                               fetch: { try await link().fetch($0, $1) },
                               bridge: {
                                   do {
                                       return try await link().bridge($0)
                                   } catch PageServeClient.Failure.refused(let reason) {
                                       refused(reason)
                                       throw PageServeClient.Failure.refused(reason)
                                   }
                               },
                               logTail: { try await link().logTail($0) })
    }

    // the only requests a page session's page keeps here, `HtmlOverlayPage.addressesOwnPage`
    private func ownCommand(_ id: UUID, _ data: Data) -> ControlResponse {
        guard let page = pages.first(where: { $0.id == id }) else { return ControlResponse(ok: false, error: "page closed") }
        let request: ControlRequest
        switch HtmlBridge.request(from: data, page: HtmlBridgePage(window: nil, session: session, pane: nil)) {
        case .success(let built): request = built
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        }
        let refusal: String?
        if request.cmd == .sessionOverlayReload {
            refusal = reload(page, target: request.args?.current == true ? .current : .original)
        } else if let navigation = request.args?.to.flatMap(HtmlNavigation.init(rawValue:)) {
            refusal = page.view?.navigate(navigation)
        } else {
            refusal = OverlayHtmlError.navigation
        }
        if let refusal { return ControlResponse(ok: false, error: refusal) }
        return ControlResponse(ok: true, result: ControlResult(id: session.uuidString))
    }

    /// rejoin gives the page session's page a new channel under `offered`, loading it again only when its last load did
    /// not finish; false when `offered` is not the page on screen. Its id is not compared: a restarted host has a new one.
    func rejoin(_ offered: PresentationPage) -> Bool {
        guard let page = pages.first, page.overlay.source == AppStore.replicaSource(offered.source) else { return false }
        guard offered.source.usesChannel, let argv = try? RemoteSession.pageServeCommand(host: env.address, token: offered.token) else { return true }
        page.channel?.onClose = nil
        page.channel?.close("replaced")
        let channel = PageServeClient()
        page.channel = channel
        open(channel, argv, for: page)
        if page.cutShort || page.overlay.loadState != .loaded { _ = reload(page, target: .current) }
        page.cutShort = false
        return true
    }

    func reloadFailed() {
        for page in pages where page.overlay.loadState == .failed { _ = reload(page, target: .current) }
    }

    func reloadOriginal() {
        for page in pages { _ = reload(page, target: .original) }
    }

    // the web view is built only once the listener is up, so its first load reaches the host
    private func open(_ forward: PhoneForward, for page: PhonePage) async {
        do {
            try await forward.start()
        } catch {
            return update(page.id) { $0.pinFailure("the page's local port could not be opened") }
        }
        guard page.forward === forward, pages.contains(where: { $0 === page }) else { return forward.stop() }
        start(page, argv: nil)
        refreshFocus()
    }

    // a forward the host's policy refuses upgrades the phone key once; any answer but changed leaves the refusal standing
    private func refused(_ id: UUID) {
        guard let page = pages.first(where: { $0.id == id }), page.forward != nil, !page.upgrading, let link = env.link else { return }
        page.upgrading = true
        let forward = page.forward
        Task {
            let upgrade = await link.upgradeKey()
            guard upgrade != .changed, page.forward === forward, pages.contains(where: { $0 === page }) else { return }
            update(page.id) { $0.pinFailure("the host does not let this phone forward to the page") }
        }
    }

    /// closeFromOrigin takes down the page the origin closed and reports it gone, as lost when the origin withdrew it
    /// after a lost channel.
    func closeFromOrigin(_ change: PresentationPageChange) {
        guard let page = page(origin: change.page) else { return }
        if change.reason == PresentationPageChange.channelLost { page.record?.channelLost = true }
        remove(page)
    }

    /// close is the title bar's button; a review is cancelled by it, which asks first when it holds anything.
    func close(_ page: PhonePage) {
        guard env.interactive(), pages.contains(where: { $0 === page }) else { return }
        if let review = page.view?.reviewPage { return review.cancel() }
        remove(page)
    }

    func setHidden(_ page: PhonePage, _ hidden: Bool) {
        guard env.interactive(), page.hidden != hidden else { return }
        page.hidden = hidden
        changed(page.id)
        layerChanged()
    }

    /// hideAll hides every shown page, so the terminal is what shows.
    func hideAll() {
        guard env.interactive() else { return }
        let shown = pages.filter { !$0.hidden }
        guard !shown.isEmpty else { return }
        for page in shown {
            page.hidden = true
            changed(page.id)
        }
        layerChanged()
    }

    func navigate(_ page: PhonePage, _ navigation: HtmlNavigation) {
        guard env.interactive() else { return }
        if let refusal = page.view?.navigate(navigation) { Self.logger.notice("page navigation refused: \(refusal, privacy: .public)") }
    }

    func reload(_ page: PhonePage) {
        guard env.interactive() else { return }
        _ = reload(page, target: .current)
    }

    /// takeDown removes every page and tells the origin nothing: the stream is gone or going, and the origin's owner
    /// loss places its pages again. `reopenLink` brings back a link's page.
    func takeDown() {
        if let page = pages.first(where: { $0.record == nil }) { link?.hidden = page.hidden }
        let all = pages
        pages = []
        for page in all { release(page) }
        if !all.isEmpty { layerChanged() }
    }

    /// command runs one origin request on the page it names, then reports the page's state under that request's number;
    /// a text action is answered with its own result.
    func command(_ command: PresentationPageCommand) {
        guard let page = page(origin: command.page) else {
            if command.action.answersWithResult { answerRefusal(command, error: "page not shown") }
            return
        }
        if command.action.answersWithResult {
            // the review's page has cards between its lines and none of the text viewer's controls
            let isFolders = page.files != nil && [.openFile, .diff].contains(command.action)
            guard page.review == nil || isFolders || page.files?.file != nil else { return answerRefusal(command, error: "a review on a phone has no text controls") }
            return queueText(command, on: page)
        }
        var refusal: String?
        switch command.action {
        case .hide, .show:
            let hidden = command.action == .hide
            if page.hidden != hidden {
                page.hidden = hidden
                layerChanged()
            }
        case .reloadOriginal: refusal = reload(page, target: .original)
        case .reloadCurrent: refusal = reload(page, target: .current)
        case .back: refusal = page.view?.navigate(.back)
        case .forward: refusal = page.view?.navigate(.forward)
        case .browser: refusal = page.view?.navigate(.browser)
        case .resize, .follow, .search, .wrap, .expand, .changes, .files, .openFile, .diff: break
        }
        if let refusal { Self.logger.notice("origin request \(command.action.rawValue, privacy: .public) not applied: \(refusal, privacy: .public)") }
        page.record?.noteApplied(command.seq)
        changed(page.id)
    }

    /// interactiveChanged takes whether pages may take input now; one that regains it runs the close it asked for meanwhile.
    func interactiveChanged(_ interactive: Bool) {
        if interactive { for page in pages { page.view?.retryClose(in: self) } }
        refreshFocus()
    }

    private func layerChanged() {
        refreshFocus()
        env.covered()
    }

    // only the top page taking input counts as seen: a card over it hides it, and a hidden page asks nothing
    private func refreshFocus() {
        let top = covering, interactive = env.interactive()
        for page in pages {
            let seen = page === top && interactive
            page.view?.setOnScreen(seen)
            page.files?.setOnScreen(seen)
            if !seen { page.view?.webView.endEditing(true) }
        }
    }

    private func queueText(_ command: PresentationPageCommand, on page: PhonePage) {
        let id = page.id, session = session
        page.record?.queueText(command, perform: { [weak self] action in
            guard let self, let current = pages.first(where: { $0.id == id }) else { return nil }
            let actions = TextPageActions(slot: .success(current.overlay), remote: false, markdown: false, sessionID: session,
                                          sink: self, folder: { pageID in self.pages.first { $0.id == pageID }?.files }, steps: { pageID in
                let page = self.pages.first { $0.id == pageID }
                return page?.files == nil ? page?.view?.textPage : page?.files?.file?.view.textPage
            })
            let response = await actions.run(action)
            guard let after = pages.first(where: { $0.id == id }) else { return nil }
            return (response, Self.state(of: after))
        }, answer: { [weak self] result in
            if !result.ok { Self.logger.notice("origin request \(command.action.rawValue, privacy: .public) not applied: \(result.error ?? "", privacy: .public)") }
            self?.env.answer(.pageResult(result))
        })
    }

    private func answerRefusal(_ command: PresentationPageCommand, error: String) {
        Self.logger.notice("origin request \(command.action.rawValue, privacy: .public) not applied: \(error, privacy: .public)")
        env.answer(.pageResult(ReplicaPage.refusal(command, error: error)))
    }

    private func reload(_ page: PhonePage, target: HtmlReloadTarget) -> String? {
        if let failure = page.overlay.requestReload(target) { return failure.message }
        apply(page)
        changed(page.id)
        return nil
    }

    private func lose(_ id: UUID) {
        guard let page = pages.first(where: { $0.id == id }) else { return }
        if env.ownSession {
            if page.overlay.loadState != .loaded { page.cutShort = true }
            // the page stays, so its own close later must not read as this loss
            guard var lost = page.record else { return }
            lost.channelLost = true
            return env.answer(.pageClosed(lost.closed))
        }
        page.record?.channelLost = true
        remove(page)
    }

    private func remove(_ page: PhonePage) {
        pages.removeAll { $0 === page }
        release(page)
        if let record = page.record { env.answer(.pageClosed(record.closed)) } else { link = nil }
        layerChanged()
    }

    private func release(_ page: PhonePage) {
        pendingStates.remove(page.id)
        page.channel?.onClose = nil
        page.forward?.stop()
        page.forward = nil
        if let files = page.files, let record = page.record { lists[record.origin] = files.leftOff }
        page.files?.close()
        page.view?.close()
        (page.files, page.view) = (nil, nil)
        if let review = page.review { finish(review, of: page.id) } else { page.channel?.close("page closed") }
    }

    // the review keeps its channel until the host has everything typed on the page
    private func finish(_ review: ReviewReplica, of id: UUID) {
        let sent = Once<Void>()
        Task {
            await review.finish()
            sent.fire(())
        }
        Task {
            try? await Task.sleep(for: Self.saveTime)
            sent.fire(())
        }
        saves[id] = Task {
            await sent.wait()
            saves[id] = nil
        }
    }

    /// saved waits until the host has what was typed on the reviews taken down here, `saveTime` at most.
    func saved() async {
        for save in Array(saves.values) { await save.value }
    }

    private func page(origin: String) -> PhonePage? {
        guard let origin = UUID(uuidString: origin) else { return nil }
        return pages.first { $0.record?.origin == origin }
    }

    /// changed queues a state report for page `id`; reports go once per main-queue turn, the latest state only.
    private func changed(_ id: UUID) {
        pendingStates.insert(id)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.flush() } }
    }

    private func flush() {
        flushScheduled = false
        let ids = pendingStates
        pendingStates.removeAll()
        for page in pages where ids.contains(page.id) {
            guard let record = page.record, var state = Self.state(of: page) else { continue }
            (state.folderChange, page.overlay.folderChange) = (page.overlay.folderChange, nil)
            env.answer(.pageState(record.stamped(state)))
        }
    }

    private static func state(of page: PhonePage) -> PresentationPageState? {
        let overlay = page.overlay
        guard let origin = overlay.replicaOf, let record = page.record else { return nil }
        return PresentationPageState(page: origin.uuidString, title: overlay.current?.title, address: overlay.current?.page,
                                     load: overlay.loadState, error: overlay.loadError,
                                     canGoBack: overlay.current?.canGoBack ?? false,
                                     canGoForward: overlay.current?.canGoForward ?? false,
                                     hidden: page.hidden, appliedSeq: record.appliedSeq,
                                     text: AppStore.textState(overlay), folder: overlay.folderState?.bounded)
    }

    /// update changes page `id`'s model value, hands it to the web view on the next turn, as the Mac's view update does,
    /// and reports it to the origin.
    private func update(_ id: UUID, _ change: (inout HtmlOverlay) -> Void) {
        guard let page = pages.first(where: { $0.id == id }) else { return }
        var overlay = page.overlay
        change(&overlay)
        guard overlay != page.overlay else { return }
        page.overlay = overlay
        changed(id)
        pendingApply.insert(id)
        guard !applyScheduled else { return }
        applyScheduled = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.applyPending() } }
    }

    /// change is `update` for the folder page itself.
    func change(_ id: UUID, _ change: (inout HtmlOverlay) -> Void) { update(id, change) }

    private func apply(_ page: PhonePage) {
        if let files = page.files { files.apply(page.overlay) } else { page.view?.apply(page.overlay) }
    }

    private func applyPending() {
        applyScheduled = false
        let ids = pendingApply
        pendingApply.removeAll()
        for page in pages where ids.contains(page.id) { apply(page) }
    }
}

extension PanePages: HtmlPageSink {
    func pageShown(_ id: UUID) -> Bool { pages.contains { $0.id == id } }

    func closePageOnRequest(_ id: UUID) -> Bool {
        guard env.interactive(), let page = pages.first(where: { $0.id == id }) else { return false }
        remove(page)
        return true
    }

    func setHtmlLoadState(_ id: UUID, state: HtmlLoadState, error: String?) {
        update(id) { $0.recordLoad(state: state, error: error) }
    }

    func setHtmlPage(_ id: UUID, _ info: HtmlPageInfo?) {
        update(id) { $0.current = info }
    }

    @discardableResult func setTextSearch(_ id: UUID, query: String) -> Int? {
        var revision: Int?
        update(id) { revision = $0.setTextSearch(query) }
        return revision
    }

    func setTextSearchReport(_ id: UUID, revision: Int, query: String, matches: Int, current: Int) {
        update(id) { $0.recordTextSearch(revision: revision, query: query, matches: matches, current: current) }
    }

    func setTextChangesReport(_ id: UUID, changes: TextChanges?) {
        update(id) { $0.recordTextChanges(changes) }
    }

    func setTextFilesReport(_ id: UUID, files: TextFiles?) {
        update(id) { $0.recordTextFiles(files) }
    }

    func setTextWrap(_ id: UUID, wrapped: Bool) {
        update(id) { _ = $0.setTextWrap(wrapped) }
    }

    func setTextExpand(_ id: UUID, expanded: Bool) {
        update(id) { _ = $0.setTextExpand(expanded) }
    }

    func setTextLogFollowing(_ id: UUID, following: Bool) {
        update(id) { _ = $0.setTextLogFollowing(following) }
    }

    func setTextLogReport(_ id: UUID, _ report: TextLogReport) {
        update(id) { $0.recordTextLog(report) }
    }
}
