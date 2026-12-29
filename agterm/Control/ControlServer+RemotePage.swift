import Foundation
import os
import agtermCore

private let replicaLogger = Logger(subsystem: "com.umputun.agterm", category: "RemotePage")

/// ReplicaPageRecord is a page this Mac shows for an origin: its replica bookkeeping and the channel a page other than a
/// URL page fetches through.
struct ReplicaPageRecord {
    var page: ReplicaPage
    let channel: PageServeClient?
    /// review is the review the page shows, which has text to send after the page is gone.
    var review: ReviewReplica?
    /// poolUser is the ssh channel a catalog row's page holds in `pool` for as long as it is shown; the pool is kept
    /// here because a closed row is gone from its store before its page is released.
    var poolUser: String?
    var pool: SshConnectionPool?
    /// forward is the port forward a page on the origin's loopback is loaded through.
    var forward: PageForward?

    init(session: UUID, origin: UUID, channel: PageServeClient?, poolUser: String? = nil, pool: SshConnectionPool? = nil,
         offer: Int? = nil) {
        page = ReplicaPage(session: session, origin: origin, offer: offer)
        self.channel = channel
        self.poolUser = poolUser
        self.pool = pool
    }
}

extension ControlServer {
    /// showReplicaPage presents `page` for session `id`'s origin; nil when shown, otherwise the refusal reason.
    func showReplicaPage(_ page: PresentationPage, forSession id: UUID) -> String? {
        guard let store = library.store(forSession: id), let session = store.session(withID: id) else { return "no such session" }
        if case .forwarded(let address) = page.source { return showForwardedPage(page, address: address, in: store, session: session) }
        // an older origin hands this over without a forward, so it would load this Mac's own server
        if case .url(let address) = page.source, HtmlSource.isLocalhostName(address) {
            return "a localhost name needs a forward"
        }
        var page = page
        // a loopback address that came without a forward names this Mac's own server
        page.fileDrops = nil
        var argv: [String]?
        let pool = page.source.usesChannel ? catalogPool(forSession: id) : nil
        let poolUser = pool.map { _ in "page:\(page.token)" }
        let path = poolUser.flatMap { pool?.lease($0) }
        if page.source.usesChannel {
            guard let host = session.remoteHost,
                  let command = try? RemoteSession.pageServeCommand(host: host, token: page.token, controlPath: path) else {
                poolUser.map { pool?.release($0) }
                return "the origin cannot be reached for this page"
            }
            argv = command
        } else if page.persistent, let failure = HtmlOverlayRegistry.shared.persistentStoreFailure() {
            return failure
        }
        // an unsized picture is sized here, for this Mac's screen, as the origin sizes its own
        if case .image(_, let width, let height) = page.source, page.pane == nil, page.sizePercent == nil, page.points.isEmpty {
            let points = imagePoints(in: store, sessionID: id, pixels: ImagePixels(width: width, height: height))
            (page.sizePercent, page.width, page.height) = (ImagePage.basePercent, points.width, points.height)
        }
        if let reason = store.presentReplicaPage(page, forSession: id) {
            poolUser.map { pool?.release($0) }
            return reason
        }
        guard let slot = store.replicaPage(page.page, forSession: id), let origin = slot.page.replicaOf else {
            poolUser.map { pool?.release($0) }
            return "page not shown"
        }
        let local = slot.page.id
        let channel = argv.map { _ in PageServeClient() }
        replicaPages[local] = ReplicaPageRecord(session: id, origin: origin, channel: channel, poolUser: poolUser, pool: pool,
                                                offer: page.offer)
        let review = slot.page.source.reviewID == nil ? nil : channel.map { ReviewReplica($0) }
        replicaPages[local]?.review = review
        if let id = slot.page.source.reviewID { reviewHosts[id] = session.remoteHost }
        _ = HtmlOverlayRegistry.shared.page(for: slot.page, store: store, backgroundColor: page.backgroundColor,
                                            replica: channel.map { HtmlReplicaLink.over($0, review: review) })
        if let channel, let argv {
            channel.onClose = { [weak self, weak store] in
                self?.replicaPages[local]?.page.channelLost = true
                store?.closeHtmlOverlay(local)
            }
            if let pool, let path {
                let launcher = pageLauncher
                Task { @MainActor [weak self] in
                    let ready = await pool.ready(path)
                    // a review released before this waits for its channel to start or close
                    guard self?.replicaPages[local] != nil else { return channel.close("page closed") }
                    guard ready else { return channel.close("no connection to \(pool.host)") }
                    channel.start(argv, launcher: launcher)
                }
            } else {
                channel.start(argv, launcher: pageLauncher)
            }
        }
        return nil
    }

    /// showForwardedPage shows a page on its origin's loopback at a free local port, then opens the forward
    /// that port reaches the origin through: a page the store refuses never starts one.
    private func showForwardedPage(_ page: PresentationPage, address: String, in store: AppStore, session: Session) -> String? {
        guard let host = session.remoteHost, let forwarded = ForwardedPage(address) else { return "invalid url" }
        guard let port = LoopbackPort.free(host: forwarded.host), let local = forwarded.url(localPort: port) else {
            return "no free local port for the page's forward"
        }
        var shown = page
        shown.source = .url(local.absoluteString)
        if let reason = store.presentReplicaPage(shown, forSession: session.id) { return reason }
        guard let slot = store.replicaPage(page.page, forSession: session.id), let origin = slot.page.replicaOf else {
            return "page not shown"
        }
        let pageID = slot.page.id
        replicaPages[pageID] = ReplicaPageRecord(session: session.id, origin: origin, channel: nil, offer: page.offer)
        _ = HtmlOverlayRegistry.shared.page(for: slot.page, store: store, backgroundColor: page.backgroundColor, replica: nil)
        let spec = forwarded.spec(localPort: port)
        let onEvent: @MainActor (PortForwardEvent) -> Void = { [weak self, weak store] event in
            guard let store, self?.replicaPages[pageID]?.forward != nil else { return }
            switch event {
            case .ready:
                if let place = store.htmlOverlaySlot(pageID) { _ = store.reloadHtmlOverlay(place.session.id, pane: place.pane) }
            case .failed(let reason): store.failHtmlOverlay(pageID, error: reason)
            }
        }
        let forward: PageForward
        if let pool = catalogPool(forSession: session.id) {
            let runner = remoteRunner
            forward = PooledForward(pool: pool, user: "forward:\(page.token)", spec: spec,
                                    runner: { await runner.run($0, deadline: 15) }, onEvent: onEvent)
        } else if let argv = try? RemoteSession.forwardCommand(host: host, spec: spec) {
            forward = RemotePortForward(argv: argv, host: forwarded.host, port: port, launcher: forwardLauncher, onEvent: onEvent)
        } else {
            store.failHtmlOverlay(pageID, error: "the port forward to \(host) cannot be started")
            return nil
        }
        replicaPages[pageID]?.forward = forward
        forward.start()
        return nil
    }

    /// replicaPageReleased stops the channel of a page that left its slot here, and tells the origin while the
    /// row's stream is up. Runs once per page, from the model's release signal.
    func replicaPageReleased(_ local: UUID) {
        guard let record = replicaPages.removeValue(forKey: local) else { return }
        record.forward?.stop()
        pendingReplicaStates.remove(local)
        remoteClients[record.page.session]?.answer(.pageClosed(record.page.closed))
        let release: @MainActor () -> Void = { record.poolUser.map { record.pool?.release($0) } }
        if let review = record.review, record.channel?.closed == false {
            record.channel?.onClose = release
            Task { await review.finish() }
            return
        }
        record.channel?.onClose = nil
        record.channel?.close("page closed")
        release()
    }

    /// closeOriginPage takes down the page the origin closed; one it withdrew after a lost channel is reported back as
    /// that loss, since the origin still holds it.
    func closeOriginPage(_ change: PresentationPageChange, forSession id: UUID) {
        if change.reason == PresentationPageChange.channelLost,
           let local = replicaPages.first(where: { $0.value.page.session == id && $0.value.page.origin.uuidString == change.page })?.key {
            replicaPages[local]?.page.channelLost = true
        }
        library.store(forSession: id)?.closeReplicaPage(change.page, forSession: id)
    }

    /// applyReplicaPageCommand runs one origin request on the page shown for it, then reports the page's state
    /// with that request's sequence number.
    func applyReplicaPageCommand(_ command: PresentationPageCommand, forSession id: UUID) {
        guard let store = library.store(forSession: id), let slot = store.replicaPage(command.page, forSession: id) else {
            if command.action.answersWithResult { answerTextAction(command, forSession: id, error: "page not shown") }
            return
        }
        let local = slot.page.id
        if command.action.answersWithResult { return queueTextAction(command, forSession: id, local: local) }
        let registry = HtmlOverlayRegistry.shared
        var refusal: String?
        switch command.action {
        case .hide, .show: store.setReplicaPageHidden(command.page, forSession: id, hidden: command.action == .hide)
        case .reloadOriginal: refusal = registry.reload(local, target: .original, store: store)?.message
        case .reloadCurrent: refusal = registry.reload(local, target: .current, store: store)?.message
        case .back: refusal = registry.navigate(local, .back)
        case .forward: refusal = registry.navigate(local, .forward)
        case .browser: refusal = registry.navigate(local, .browser)
        case .resize: store.resizeReplicaPage(command.page, forSession: id, sizePercent: command.sizePercent,
                                              points: command.points, merge: command.merge == true)
        case .follow, .search, .wrap, .expand, .changes, .files, .openFile, .diff: return
        }
        if let refusal {
            replicaLogger.notice("origin request \(command.action.rawValue, privacy: .public) not applied: \(refusal, privacy: .public)")
        }
        guard replicaPages[local] != nil else { return }
        replicaPages[local]?.page.noteApplied(command.seq)
        replicaPageChanged(local)
    }

    /// queueTextAction runs an origin text action on page `local` after the ones queued before it, then answers it with
    /// the page's text state.
    private func queueTextAction(_ command: PresentationPageCommand, forSession id: UUID, local: UUID) {
        guard replicaPages[local] != nil else { return answerTextAction(command, forSession: id, error: "page not shown") }
        replicaPages[local]?.page.queueText(command, perform: { [weak self] action in
            guard let self, let store = library.store(forSession: id), let slot = store.replicaPage(command.page, forSession: id),
                  slot.page.id == local else { return nil }
            let response = await runTextPageAction(action, in: store, sessionID: id, pane: slot.pane)
            return (response, store.replicaPageState(local, appliedSeq: replicaPages[local]?.page.appliedSeq ?? 0))
        }, answer: { [weak self] result in
            if !result.ok { replicaLogger.notice("origin request \(command.action.rawValue, privacy: .public) not applied: \(result.error ?? "", privacy: .public)") }
            self?.remoteClients[id]?.answer(.pageResult(result))
        })
    }

    private func answerTextAction(_ command: PresentationPageCommand, forSession id: UUID, error: String) {
        replicaLogger.notice("origin request \(command.action.rawValue, privacy: .public) not applied: \(error, privacy: .public)")
        remoteClients[id]?.answer(.pageResult(ReplicaPage.refusal(command, error: error)))
    }

    /// replicaPageChanged queues a state report for page `local`; reports are sent once per main-queue turn,
    /// the latest state of each page only.
    func replicaPageChanged(_ local: UUID) {
        guard replicaPages[local] != nil else { return }
        pendingReplicaStates.insert(local)
        guard !replicaFlushScheduled else { return }
        replicaFlushScheduled = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.flushReplicaStates() } }
    }

    private func flushReplicaStates() {
        replicaFlushScheduled = false
        let pages = pendingReplicaStates
        pendingReplicaStates.removeAll()
        for local in pages {
            guard let record = replicaPages[local], let store = library.store(forSession: record.page.session),
                  var state = store.replicaPageState(local, appliedSeq: record.page.appliedSeq) else { continue }
            state.folderChange = store.takeFolderChange(local)
            remoteClients[record.page.session]?.answer(.pageState(record.page.stamped(state)))
        }
    }
}
