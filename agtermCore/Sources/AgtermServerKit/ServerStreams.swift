import Foundation
import agtermCore

/// ServerStreams is agterm-server's side of the streams a presenting Mac opens: its presentation subscriptions,
/// overlay job helpers and page channels, through the engines the Mac's control server shares.
@MainActor
final class ServerStreams: PresentationStreamHost, OverlayJobStreamHost, PageServeHost, CatalogStreamHost {
    let store: AppStore
    let catalogID: UUID
    lazy var presentationHub = PresentationHub(staleTimeout: 30) { [weak self] in self?.now() ?? Date() }
    let overlayJobs: OverlayJobs
    var presentationStreams: [PresentationStream] = []
    lazy var mailRelay = PresentationMailRelay { [unowned self] in
        presentationHub.subscribedSessions.forEach(store.publishPresentationMail(forSession:))
    }
    var presentationHeartbeat: Task<Void, Never>?
    var presentationHelloDeadline: TimeInterval = 10
    var overlayJobStreams: [String: OverlayJobStream] = [:]
    var pendingJobCancels: Set<String> = []
    var pageServeStreams: [UUID: PageServeStream] = [:]
    var pendingPageClaims: [String: PendingPageClaim] = [:]
    /// originEpoch names this server run in respawn counts, so a viewer never reads a restarted counter as older.
    let originEpoch = UUID().uuidString
    private var respawnGenerations: [UUID: [String: Int]] = [:]
    /// now is the clock pending deadlines are checked against at an offer or an answer, and the clock
    /// `presentationHub` ages view reports and heartbeats by.
    var now: @MainActor () -> Date = Date.init
    /// checkPage reads a file page's file before it is handed over; a click runs it off the main actor.
    var checkPage: @Sendable (HtmlSource, ControlSessionOverlayOpenOptions)
        -> Result<ControlSessionOverlayOpenOptions, ServerActions.PageCheckFailure> = ServerActions.checkedPage
    /// dispatch runs a page's bridge request through the server's own dispatcher.
    var dispatch: ((ControlRequest) async -> ControlResponse)?
    var catalogStreams: [CatalogStream] = []
    var catalogHeartbeat: Task<Void, Never>?
    /// catalogWorkspaces projects the store's workspaces into the catalog, with each session's activity when asked.
    var catalogWorkspaces: @MainActor (Bool) -> [CatalogWorkspace] = { _ in [] }
    /// catalogRecent is the server's Recent Closed list as the catalog carries it.
    var catalogRecent: @MainActor () -> [ControlRecentItem]? = { nil }
    var catalogVersions = CatalogVersions(server: "", protocolVersion: PresentationCodec.version, catalog: CatalogCodec.version)
    /// snapshotBook holds the files offered for viewers' `open` rules and saves.
    lazy var snapshotBook = SnapshotOfferBook(clock: { [unowned self] in now() })
    var snapshotOffers: SnapshotOfferBook? { snapshotBook }
    /// pageAttachments are the server's page rows handed to the Macs that attach them.
    lazy var pageAttachments = PageAttachmentBook(clock: { [unowned self] in now() }, servedPage: { [unowned self] id, page in
        // a pending close included, so a page serves its viewer through undo
        guard let row = store.session(withID: id) ?? store.pendingCloseSession(withID: id), row.content == .page,
              row.htmlOverlay?.id == page else { return nil }
        return row.htmlOverlay
    })
    /// catalogHub numbers the catalog in this run's epoch, the same one respawn counts carry.
    lazy var catalogHub = CatalogHub(epoch: originEpoch, staleTimeout: 30) { [unowned self] in catalogSnapshot(activity: false) }
    /// activityHub serves the viewers asking for activity, in an epoch of its own: a status change moves no revision of
    /// `catalogHub`. Its publisher tracks what `refreshCatalogs` is not called for, such as a status a viewer cleared.
    lazy var activityHub = CatalogHub(epoch: originEpoch + ".activity", staleTimeout: 30) { [unowned self] in
        catalogSnapshot(activity: true)
    }
    lazy var activityPublisher = CatalogPublisher(hub: activityHub, whileWatched: true)

    var catalogHelloDeadline: TimeInterval { presentationHelloDeadline }
    var catalogHubs: [CatalogHub] { [catalogHub, activityHub] }

    func catalogSubscription(for hello: CatalogHello) -> CatalogSubscription {
        .serve(hello.activity == true ? activityHub : catalogHub, catalogVersions)
    }

    func catalogViewersChanged() { activityPublisher.publish() }

    /// refreshCatalogs publishes what a served command or an observed pane changed.
    func refreshCatalogs() {
        catalogHub.refresh()
        activityPublisher.markDirty()
    }

    private func catalogSnapshot(activity: Bool) -> CatalogSnapshot {
        CatalogSnapshot(epoch: "", rev: 0, catalogID: catalogID, versions: catalogVersions,
                        workspaces: catalogWorkspaces(activity), recent: catalogRecent())
    }

    /// paneShell is the shell pid behind a pane's or scratch's identity.
    var paneShell: (UUID) -> Int32? = { _ in nil }

    init(store: AppStore, catalogID: UUID, overlayJobs: OverlayJobs) {
        self.store = store
        self.catalogID = catalogID
        self.overlayJobs = overlayJobs
        store.presentationHub = presentationHub
        store.overlayJobs = overlayJobs
        presentationHub.onOwnerLost = { [weak self] session, owner in self?.ownerLost(session, owner: owner) }
        presentationHub.onPresenterGranted = { [weak self] session in self?.offerPending(session) }
        presentationHub.onLeadReport = { [weak self] session in self?.offerPending(session) }
        presentationHub.onOpenWork = { [weak self] session in self?.reconcileOpenWork(session) }
        presentationHub.onPresenterFrame = { [weak self] session, sender, body in
            self?.receivePresenterFrame(body, forSession: session, from: sender)
        }
        RemotePageEnds.shared.onEnd = { [weak self] page in self?.pageServeStreams[page]?.shutdown() }
        RemotePageEnds.shared.onDrain = { [weak self] page in self?.pageServeStreams.removeValue(forKey: page)?.drain() }
        RemotePageEnds.shared.onWithdrawn = { [weak self] page in
            self?.pendingPageClaims = self?.pendingPageClaims.filter { $0.value.page != page } ?? [:]
            self?.pageServeStreams.removeValue(forKey: page)?.shutdown()
        }
        overlayJobs.onFinished = { [weak self] job in
            self?.pendingJobCancels.remove(job.id)
            self?.store.finishRemoteOverlay(job)
        }
        mailRelay.start()
    }

    // MARK: presentation

    func presentationSourceExists(_ session: UUID) -> Bool {
        store.session(withID: session) != nil || store.pendingCloseSession(withID: session) != nil
    }

    func presentationSnapshot(forSession id: UUID) -> PresentationSnapshot {
        var snapshot = store.presentationSnapshot(forSession: id, now: Date())
        snapshot.respawns = PresentationRespawns(epoch: originEpoch, generations: respawnGenerations[id] ?? [:])
        return snapshot
    }

    func prepareForPresentationStream() {}

    /// noteRespawn publishes that `daemon` runs a fresh shell for `session`, which carries its viewers across.
    func noteRespawn(session: UUID, daemon: String) {
        var counts = respawnGenerations[session] ?? [:]
        let generation = (counts[daemon] ?? 0) + 1
        counts[daemon] = generation
        respawnGenerations[session] = counts
        presentationHub.publish(.respawn(PresentationRespawns(epoch: originEpoch, generations: [daemon: generation])),
                                session: session)
    }

    // a headless origin has nowhere to draw what a lost viewer held: an ask, pick, page or unclaimed job waits for
    // another viewer, and a claimed or running job keeps its slot until its helper reports. The hub's pass offers it
    // a turn later, after the interrupted close or withdraw a stalled send dropped its viewer in has finished
    private func ownerLost(_ session: UUID, owner: Int) {
        store.returnAskToPending(forSession: session, owner: owner)
        SessionPickBook.shared.returnToPending(session: session, owner: owner)
        store.remoteOverlayOwnerLost(forSession: session, owner: owner)
    }

    // the pass moves held work to the viewer leading its pane, then offers pending work as `offerPending` does
    private func reconcileOpenWork(_ session: UUID) {
        var moves = OpenWorkMoves()
        presentationHub.batch(session: session) { moves = store.reconcileOpenWork(forSession: session, now: now()) }
        guard moves.offered else { return }
        scheduleOverlayJobExpiry(after: OverlayJobs.launchWindow)
        schedulePageClaimExpiry(after: AppStore.pageClaimWindow)
    }

    // held work goes to the viewer each piece routes to, once that viewer takes held work; a grant, a lead report and
    // a lost viewer can each change who that is
    private func offerPending(_ session: UUID) {
        var offered = false
        presentationHub.batch(session: session) { offered = store.offerPendingInteractions(forSession: session, now: now()) }
        guard offered else { return }
        scheduleOverlayJobExpiry(after: OverlayJobs.launchWindow)
        schedulePageClaimExpiry(after: AppStore.pageClaimWindow)
    }

    func receivePresenterFrame(_ body: PresentationFrame.Body, forSession sessionID: UUID, from sender: Int) {
        switch body {
        case .askResolve(let answer):
            // an answer past the deadline ends the ask instead, whether or not its expiry ran yet
            guard !store.expireInteraction(answer.id, now: now()) else { return }
            store.resolveRemoteAsk(answer, forSession: sessionID)
        case .askRejected(let ref) where store.isPresentingRemotely(ref, forSession: sessionID):
            store.returnAskToPending(forSession: sessionID, owner: ref.owner)
        case .pickResolve(let answer):
            guard !store.expireInteraction(answer.id, now: now()) else { return }
            SessionPickBook.shared.resolveRemote(answer, session: sessionID)
        case .pickRejected(let ref):
            SessionPickBook.shared.returnToPending(session: sessionID, owner: ref.owner, refused: ref)
        case .overlayRejected(let change):
            store.rejectRemoteOverlay(change.job, forSession: sessionID, from: sender)
        case .overlayClosed(let change):
            store.remoteOverlaySurfaceClosed(change.job, forSession: sessionID, from: sender)
        case .panelTyped(let typed):
            guard let shown = store.sessionTyped(typed, over: sessionID, from: sender) else { return }
            store.applyPanelTyped(typed, forSession: shown, reset: ServerActions.macDefaults.effectiveStatusReset,
                                  badgeReset: ServerActions.macDefaults.effectiveBadgeReset)
        case .pageState, .pageResult, .pageClosed, .pageRejected:
            store.receiveRemotePageFrame(body, forSession: sessionID, from: sender)
        case .linkClick(let click):
            receiveLinkClick(click, forSession: sessionID, from: sender)
        case .folderOpen(let open):
            receiveFolderOpen(open, forSession: sessionID, from: sender)
        case .statusClear(let clear):
            store.applyPresenterClear(clear, forSession: sessionID, reset: ServerActions.macDefaults.effectiveStatusReset)
        case .statusSeen(let seen):
            store.applyPresenterSeen(seen, forSession: sessionID, badgeReset: ServerActions.macDefaults.effectiveBadgeReset)
        case .rename(let rename):
            presentationHub.send(.renameResult(store.applyPresenterRename(rename, forSession: sessionID)), toOwner: sender)
        default:
            break
        }
    }

    // MARK: pages

    /// handOver gives a checked page to the Mac presenting `session`, or holds it for the next one.
    func handOver(_ overlay: HtmlOverlay, in session: Session, options: ControlSessionOverlayOpenOptions) -> RemotePageOpen {
        let result = store.openRemotePage(session.id, overlay: overlay, options: options, now: now())
        if result == .opened, overlay.source.kind != .url { schedulePageClaimExpiry(after: AppStore.pageClaimWindow) }
        return result
    }

    func folderStore(_: UUID) -> AppStore? { store }

    func claimRemotePage(token: String) -> (page: UUID, served: PageServeClaim)? {
        store.claimRemotePage(token: token, now: now()).map {
            ($0.overlay.id, PageServeClaim(source: $0.overlay.source, links: $0.overlay.markdownLinks, log: $0.overlay.textLog))
        }
    }

    func remotePagePlace(_ page: UUID) -> (session: UUID, pane: OverlayPane?, window: UUID?)? {
        store.presentedPageSlot(page).map { ($0.session.id, $0.pane, catalogID) }
    }

    func emitPageEvent(_ event: PageEvent, from stream: PageServeStream) -> Bool {
        store.emitRemotePageEvent(event, from: stream, attachments: pageAttachments)
    }

    func pageChannelLost(_ page: UUID) {
        if !reofferLostPage(page) { store.withdrawRemotePage(page) }
    }

    func claimPageAttachment(_ token: String) -> ControlResponse? { pageAttachments.claim(token) }

    func adoptPageAttachment(descriptor: Int32, claim: UUID) -> Bool {
        pageAttachments.adopt(descriptor: descriptor, claim: claim, host: self)
    }

    func dropPageAttachmentClaim(_ claim: UUID) -> Bool { pageAttachments.dropClaim(claim) }

    func pageAttachmentClosed(_ attachment: PageServeStream.Attachment) { pageAttachments.closed(attachment) }

    func pageAttachmentPlace(_ attachment: PageServeStream.Attachment, page: UUID) -> (session: UUID, pane: OverlayPane?, window: UUID?)? {
        pageAttachments.serves(attachment, page: page) ? (attachment.session, nil, catalogID) : nil
    }

    func isCurrentPageClaim(_ page: UUID, token: String) -> Bool { store.remotePageClaimToken(page) == token }

    func isPageCandidateClaim(_ page: UUID, token: String) -> Bool { store.pageCandidateClaimed(page, token: token) }

    func commitPageCandidate(_ page: UUID, token: String) -> PageMove? { store.commitPageCandidate(page, token: token) }

    func finishPageMove(_ move: PageMove) { store.finishPageMove(move) }

    func pageCandidateFailed(_ page: UUID, token: String) -> Bool { store.failPageCandidate(page, token: token) }

    func closeReview(_ id: UUID, _ exit: ReviewExit) -> ReviewFailure? { store.closeReview(id, exit) }

    func reofferLostPage(_ page: UUID) -> Bool { store.remotePageLost(page) }

    func endRemotePage(_ page: UUID) { _ = store.closeLostPage(page) }

    func dispatchPageBridge(_ request: ControlRequest) async -> ControlResponse? {
        await dispatch?(request)
    }

    nonisolated static func pageMimeType(_ path: String) -> String {
        mimeTypes[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
    }

    private nonisolated static let mimeTypes = [
        "html": "text/html", "htm": "text/html", "css": "text/css", "js": "text/javascript", "mjs": "text/javascript",
        "json": "application/json", "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg",
        "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "ico": "image/x-icon", "txt": "text/plain",
        "md": "text/markdown", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "wasm": "application/wasm", "xml": "application/xml", "pdf": "application/pdf", "mp4": "video/mp4",
        "webm": "video/webm", "mp3": "audio/mpeg", "wav": "audio/wav",
    ]

    /// schedulePageClaimExpiry ends every channel page whose channel was not claimed in time, once `seconds` passed.
    func schedulePageClaimExpiry(after seconds: TimeInterval) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((seconds + 0.1) * 1_000_000_000))
            guard let self else { return }
            store.expireRemotePageClaims(now: now())
        }
    }

    // MARK: adoption

    /// adopt takes a streaming command's connection once its reply is written; false leaves the descriptor to the
    /// socket to close. A job or page whose ok reply never reached its helper is given up here.
    func adopt(_ conn: Int32, request: ControlRequest, response: ControlResponse, written: Bool) -> Bool {
        switch request.cmd {
        case .zmxPresent:
            guard written, response.ok, let session = response.result?.id.flatMap(UUID.init(uuidString:)) else { return false }
            adoptPresentationStream(descriptor: conn, session: session)
        case .catalogSubscribe:
            guard written, response.ok else { return false }
            adoptCatalogStream(descriptor: conn)
        case .sessionOverlayJobRun:
            guard response.ok, let job = response.result?.id else { return false }
            guard written else {
                overlayJobs.helperGone(job)
                return false
            }
            adoptOverlayJobStream(descriptor: conn, job: job)
        case .sessionOverlayPageServe:
            guard response.ok, let page = response.result?.id.flatMap(UUID.init(uuidString:)), let token = request.target else {
                return false
            }
            guard written else {
                pageClaimUnanswered(page, token: token)
                return false
            }
            adoptPageServeStream(descriptor: conn, page: page, token: token)
        default:
            return false
        }
        return true
    }

    func shutdown() {
        mailRelay.stop()
        shutdownPresentationStreams()
        shutdownCatalogStreams()
        for stream in overlayJobStreams.values { stream.shutdown() }
        for stream in pageServeStreams.values { stream.shutdown() }
        pageAttachments.shutdown()
        snapshotBook.shutdown()
    }
}

// MARK: - forwarded clicks

extension ServerStreams {
    /// receiveLinkClick opens the page a path clicked on viewer `sender` names, on that viewer, the way a Mac origin
    /// does: the path resolves against the pane's directory here, and only page routes open. A click asking for a
    /// snapshot whose file one of its selectors takes is answered with a claim on that file instead, and one that
    /// forbids a page gets nothing else. A click asking to save its file is offered that file and never a page. Every
    /// other click is answered with one refusal to that viewer, naming the click when it carried an id; a click whose
    /// viewer left meanwhile is dropped.
    func receiveLinkClick(_ click: PresentationLinkClick, forSession id: UUID, from sender: Int) {
        let clickID = click.click
        guard let target = store.forwardedClickPane(id, pane: click.pane) else {
            return refuseLinkClick(.paneNotAttached, to: sender, click: clickID)
        }
        let origin = LinkPolicy.ClickOrigin.pane(id)
        let candidates = LinkPolicy.locations(for: click.raw, origin: origin, cwd: target.cwd)
        let check = checkPage
        let liveText = presentationHub.supports(PresentationHub.pageTextKind, owner: sender)
        let selectors = presentationHub.snapshotSelectors(click, from: sender)
        let pageless = click.snapshotOnly == true || click.saves
        Task { @MainActor [weak self] in
            let (route, present, snapshot, saved, opening) = await Task.detached(priority: .userInitiated) {
                let exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
                let route = LinkPolicy.resolvedRoute(for: click.raw, candidates: candidates, mode: click.mode, origin: origin,
                                                     exists: exists)
                let present = route.localFile.map { exists($0.path(percentEncoded: false)) } ?? false
                let snapshot = present ? SnapshotCandidate.find(route, selectors: selectors) : nil
                let opening = present && snapshot == nil && !pageless
                    ? Self.clickedPage(route, logs: liveText, from: sender).map { ($0.source, check($0.source, $0.options)) } : nil
                return (route, present, snapshot, click.saves ? SnapshotCandidate.save(route) : nil, opening)
            }.value
            guard let self, presentationHub.isConnected(owner: sender) else { return }
            // a location nobody found routes as typed, and a relative one then has nothing to open
            if route == .ignore, !candidates.isEmpty { return refuseLinkClick(.notFound, to: sender, click: clickID) }
            switch route {
            case .image, .markdown, .text, .document, .pdf, .reveal:
                guard present else { return refuseLinkClick(.notFound, to: sender, click: clickID) }
            default:
                break
            }
            if let saved, let clickID { return presentationHub.answerSave(saved, click: clickID, book: snapshotBook, to: sender) }
            if let snapshot, let clickID, store.session(withID: id) != nil {
                return presentationHub.offerSnapshot(snapshot, click: clickID, book: snapshotBook, to: sender)
            }
            if pageless { return refuseLinkClick(.hidden, to: sender, click: clickID) }
            guard let (source, checked) = opening else { return refuseLinkClick(.notAPage, to: sender, click: clickID) }
            guard case .success(let options) = checked, let session = store.session(withID: id), !session.hudActive,
                  !session.overlayHidden(nil),
                  handOver(ServerActions.pageOverlay(source, options: options), in: session, options: options) == .opened
            else { return refuseLinkClick(.notOpened, to: sender, click: clickID) }
        }
    }

    /// receiveFolderOpen shows viewer `sender` the checkout the pane it named works in, as a Mac origin does.
    private func receiveFolderOpen(_ open: PresentationFolderOpen, forSession id: UUID, from sender: Int) {
        guard let target = store.forwardedClickPane(id, pane: open.pane) else { return refuseLinkClick(.paneNotAttached, to: sender, click: nil) }
        let shell = paneShell(open.pane)
        Task { @MainActor [weak self] in
            let start = await Task.detached(priority: .userInitiated) {
                // a running shell whose folder is gone opens nothing, never the folder it was in before
                let folders = shell.map(ProcCwd.folders) ?? (shell: target.cwd, programs: [])
                return folders.shell.map { FileTreeReader.start(from: $0, programs: folders.programs) }
            }.value
            guard let self, presentationHub.isConnected(owner: sender) else { return }
            if case .failure(let failure)? = start { return refuseLinkClick(.folder(failure.message), to: sender, click: nil) }
            guard case .success(let start)? = start, let session = store.session(withID: id), !session.hudActive, !session.overlayHidden(nil)
            else { return refuseLinkClick(.folderNotOpened, to: sender, click: nil) }
            let options = ControlSessionOverlayOpenOptions.folder(start, sizePercent: open.sizePercent, forwardedTo: sender)
            guard handOver(ServerActions.pageOverlay(.files(root: start.root), options: options), in: session, options: options) == .opened
            else { return refuseLinkClick(.folderNotOpened, to: sender, click: nil) }
        }
    }

    /// clickedPage is the page a click's route opens, with the options a Mac origin gives a clicked page and the
    /// clicking viewer `sender` it opens on; nil for a route that opens none. A log opens as a log page only when
    /// `logs` says that viewer can follow it.
    nonisolated static func clickedPage(_ route: LinkPolicy.Route, logs: Bool,
                                        from sender: Int) -> (source: HtmlSource, options: ControlSessionOverlayOpenOptions)? {
        let source: HtmlSource, sizePercent: Int?
        var textLog: TextLog?
        if case .text(let link) = route, logs, link.opensAsLog { textLog = TextLog(tail: TextPage.defaultTail, follow: true) }
        switch route {
        case .image(let url, _): (source, sizePercent) = (.image(path: url.path(percentEncoded: false)), nil)
        case .markdown(let url, _, let percent): (source, sizePercent) = (.markdown(path: url.path(percentEncoded: false)), percent)
        case .text(let link): (source, sizePercent) = (.text(path: link.url.path(percentEncoded: false), line: link.line), link.sizePercent)
        case .document(let url, _, let percent): (source, sizePercent) = (.document(path: url.path(percentEncoded: false)), percent)
        case .pdf(let url, _, let percent): (source, sizePercent) = (.pdf(path: url.path(percentEncoded: false)), percent)
        case .reveal, .ignore, .browser, .overlay, .forwardRemote, .selectSession: return nil
        }
        let navigation = if case .markdown = source { true } else { false }
        return (source, ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: sizePercent,
                                                         backgroundColor: nil, page: source, navigation: navigation,
                                                         clicked: true, textLog: textLog, forwardedTo: sender))
    }

    private func refuseLinkClick(_ reason: RemoteLinkRefusal, to sender: Int, click: UUID?) {
        presentationHub.send(.linkRefused(PresentationLinkRefusal(reason: reason, click: click)), toOwner: sender)
    }
}
