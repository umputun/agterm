import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

@MainActor
struct ServerStreamsTests {
    let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    var streams: ServerStreams { harness.actions.streams }

    func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    final class Viewer: @unchecked Sendable {
        private let fd: Int32
        private let state = NSCondition()
        private var queue: [PresentationFrame] = []
        private var storedGen = 0
        private var ended: String?
        private var disconnected = false
        private let writes = NSLock()
        private let finished = DispatchSemaphore(value: 0)

        private(set) var missed: String?

        var gen: Int { state.withLock { storedGen } }

        init(fd: Int32) {
            self.fd = fd
            Thread { [self] in readFrames() }.start()
        }

        func send(_ body: PresentationFrame.Body) throws {
            try write(try PresentationCodec.encode(PresentationFrame(gen: gen, rev: 0, body: body)))
        }

        func write(_ data: Data) throws {
            try writes.withLock {
                guard !disconnected else { throw UnixSocket.Failure.system("viewer disconnected") }
                try sendNoSignal(fd, data)
            }
        }

        func disconnect() {
            let first = writes.withLock {
                defer { disconnected = true }
                return !disconnected
            }
            guard first else { return }
            shutdown(fd, Int32(SHUT_RDWR))
            finished.wait()
            close(fd)
        }

        func next(within seconds: TimeInterval = 60) -> PresentationFrame? {
            let deadline = Date().addingTimeInterval(seconds)
            state.lock()
            defer { state.unlock() }
            while queue.isEmpty {
                if let ended {
                    missed = ended
                    return nil
                }
                guard state.wait(until: deadline) else {
                    missed = "no frame within \(seconds) s"
                    return nil
                }
            }
            return queue.removeFirst()
        }

        private func readFrames() {
            var bytes: [UInt8] = []
            var byte: UInt8 = 0
            var reason = "end of stream"
            var decoded = 0
            var sawHello = false
            while true {
                let count = read(fd, &byte, 1)
                if count < 0, errno == EINTR { continue }
                guard count == 1 else {
                    if count < 0 { reason = "read failed: \(String(cString: strerror(errno)))" }
                    break
                }
                guard byte == UInt8(ascii: "\n") else {
                    bytes.append(byte)
                    continue
                }
                let frame: PresentationFrame
                do {
                    frame = try PresentationCodec.decode(Data(bytes))
                } catch {
                    let start = String(decoding: bytes.prefix(160), as: UTF8.self)
                    reason = "undecodable frame after \(decoded) frames (hello \(sawHello ? "seen" : "not seen")), "
                        + "\(bytes.count) bytes: \(error); starts \(start.debugDescription)"
                    break
                }
                decoded += 1
                if case .hello = frame.body { sawHello = true }
                bytes.removeAll()
                if frame.body == .ping { try? send(.ack) }
                state.withLock {
                    if case .hello = frame.body { storedGen = frame.gen }
                    queue.append(frame)
                    state.broadcast()
                }
            }
            state.withLock {
                ended = reason
                state.broadcast()
            }
            finished.signal()
        }

        private(set) var bodies: [PresentationFrame.Body] = []
        private(set) var delivered: [PresentationFrame.Body] = []
        private var committed: [PresentationFrame.Body] = []
        private var batch = PresentationPendingBatch()

        private func takeCommitted(_ match: (PresentationFrame.Body) -> Bool) -> PresentationFrame.Body? {
            guard let index = committed.firstIndex(where: match) else { return nil }
            let found = committed[index]
            committed.removeSubrange(...index)
            return found
        }

        func first(within seconds: TimeInterval = 60, where match: (PresentationFrame.Body) -> Bool) -> PresentationFrame.Body? {
            if let found = takeCommitted(match) { return found }
            let deadline = Date().addingTimeInterval(seconds)
            while true {
                let remaining = deadline.timeIntervalSinceNow
                guard remaining > 0 else {
                    missed = "no match within \(seconds) s"
                    return nil
                }
                guard let frame = next(within: remaining) else { return nil }
                bodies.append(frame.body)
                if case .pendingChunk(let chunk) = frame.body {
                    batch.add(chunk)
                    continue
                }
                if frame.body == .pendingCommit {
                    let entries = (try? batch.commit()) ?? []
                    delivered += entries
                    committed += entries
                    if match(frame.body) { return frame.body }
                    if let found = takeCommitted(match) { return found }
                    continue
                }
                if match(frame.body) { return frame.body }
            }
        }
    }

    func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    func connect(_ session: Session, mode: PresentationMode = .mirror,
                 kinds: [String] = PresentationHub.supportedKinds) async throws -> Viewer {
        var fds: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        streams.adoptPresentationStream(descriptor: fds[0], session: session.id)
        let viewer = Viewer(fd: fds[1])
        try viewer.send(.hello(PresentationHello(version: PresentationCodec.version, kinds: kinds, mode: mode)))
        let snapshot = await offPool { viewer.first { if case .snapshot = $0 { true } else { false } } }
        #expect(snapshot != nil, "\(viewer.missed ?? "")")
        return viewer
    }

    @Test func aSessionClosedForGoodEndsItsViewersWithEndedThenEndOfStream() async throws {
        let session = try newSession()
        let viewer = try await connect(session)
        defer { viewer.disconnect() }

        harness.store.closeSession(session.id)

        let ended = await offPool { viewer.first { $0 == .ended } }
        #expect(ended == .ended)
        let after = await offPool { viewer.next(within: 10) }
        #expect(after == nil)
        #expect(viewer.missed == "end of stream")
    }

    @Test func aViewerKeepsItsStreamThroughTheUndoGraceAndAnUndo() async throws {
        let session = try newSession()
        let viewer = try await connect(session)
        defer { viewer.disconnect() }

        #expect(harness.store.softCloseSession(session.id, grace: 60))
        streams.dropOrphanedPresentationStreams()
        #expect(harness.store.undoPendingClose())
        _ = harness.store.setContext("back", forSession: session.id)

        let change = await offPool { viewer.first { if case .context = $0 { true } else { false } } }
        #expect(change == .context("back"))
    }

    @Test(arguments: [false, true])
    func aReconnectToASessionRemovedForGoodGetsHelloThenEnded(sweptBeforeHello: Bool) async throws {
        let session = try newSession()
        harness.store.closeSession(session.id)
        var fds: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        streams.adoptPresentationStream(descriptor: fds[0], session: session.id)
        if sweptBeforeHello { streams.dropOrphanedPresentationStreams() }
        let viewer = Viewer(fd: fds[1])
        defer { viewer.disconnect() }

        try viewer.send(.hello(PresentationHello(version: PresentationCodec.version, kinds: PresentationHub.supportedKinds,
                                                 mode: .mirror)))

        let frames = await offPool { [viewer.next(), viewer.next(), viewer.next(within: 10)] }
        guard case .hello? = frames[0]?.body else { Issue.record("no hello, got \(String(describing: frames[0]))"); return }
        #expect(frames[1]?.body == .ended)
        #expect(frames[1]?.gen == frames[0]?.gen)
        #expect(frames[2] == nil)
    }

    func drop(_ viewer: Viewer, from session: Session) async {
        viewer.disconnect()
        let released = await eventually { !streams.presentationHub.hasPresenter(session: session.id) }
        #expect(released)
    }

    func presenter(for session: Session, kinds: [String] = PresentationHub.supportedKinds) async throws -> Viewer {
        let viewer = try await connect(session, mode: .presenter, kinds: kinds)
        try viewer.send(.presenterAcquire)
        let granted = await offPool { viewer.first { $0 == .presenterGranted || $0 == .presenterRefused } }
        #expect(granted == .presenterGranted)
        return viewer
    }

    @Test func aPickWhosePresenterLeavesReachesTheMirrorThatTakesOver() async throws {
        let session = try newSession()
        let viewer = try await presenter(for: session)
        let mirror = try await connect(session, mode: .presenter)
        defer { mirror.disconnect() }
        try mirror.send(.presenterAcquire)
        let refused = await offPool { mirror.first { $0 == .presenterGranted || $0 == .presenterRefused } }
        #expect(refused == .presenterRefused)
        let pick = PendingPick(id: UUID().uuidString, items: [ControlPickItem(id: "a", label: "A")])
        #expect(harness.actions.openPick(pick, session: session.id.uuidString, window: nil, follow: false).ok)
        let first = await offPool { viewer.first { if case .pickRequest = $0 { true } else { false } } }
        #expect(first != nil)

        await drop(viewer, from: session)
        let vacant = await offPool { mirror.first { $0 == .presenterVacant } }
        #expect(vacant == .presenterVacant)
        try mirror.send(.presenterAcquire)
        let granted = await offPool { mirror.first { $0 == .presenterGranted || $0 == .presenterRefused } }
        #expect(granted == .presenterGranted)

        let offered = await offPool { mirror.first { if case .pickRequest = $0 { true } else { false } } }
        guard case .pickRequest(let shown)? = offered else { Issue.record("no pick offer: \(mirror.missed ?? "")"); return }
        #expect(shown.id == pick.id)
    }

    func openAsk(_ ask: PendingAsk, on session: Session) -> ControlResponse {
        harness.actions.openAsk(ask, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(), follow: false)
    }

    func askOutcome(_ id: String) -> ControlAskResult? { harness.actions.askResult(id, window: nil).result?.ask }

    private static func ask(form: AskForm? = nil) -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")], form: form)
    }

    @Test func anAskThePresenterAnswersSettles() async throws {
        let session = try newSession()
        let viewer = try await presenter(for: session)
        defer { viewer.disconnect() }
        let ask = Self.ask()

        #expect(openAsk(ask, on: session).ok)
        #expect(askOutcome(ask.id)?.result == .pending)
        let request = await offPool { viewer.first { if case .askRequest = $0 { true } else { false } } }
        guard case .askRequest(let shown)? = request else { Issue.record("no ask request"); return }
        try viewer.send(.askResolve(PresentationAskAnswer(id: shown.id, owner: shown.owner, button: "yes", offer: shown.offer)))

        let settled = await eventually { askOutcome(ask.id)?.id == "yes" }
        #expect(settled)
        #expect(session.askPending == nil)
    }

    @Test func anAskWhosePresenterLeavesWaitsAndAStaleAnswerIsDropped() async throws {
        let session = try newSession()
        let viewer = try await presenter(for: session)
        let ask = Self.ask()
        #expect(openAsk(ask, on: session).ok)
        let request = await offPool { viewer.first { if case .askRequest = $0 { true } else { false } } }
        guard case .askRequest(let shown)? = request else { Issue.record("no ask request"); return }

        viewer.disconnect()

        let returned = await eventually { session.askPending?.id == ask.id && !session.askPresentedRemotely }
        #expect(returned)
        streams.receivePresenterFrame(.askResolve(PresentationAskAnswer(id: shown.id, owner: shown.owner, button: "yes")),
                                      forSession: session.id, from: shown.owner)
        #expect(askOutcome(ask.id)?.result == .pending)
    }

    private func openOverlay(on session: Session, page: HtmlSource? = nil, pane: OverlayPane? = nil) -> ControlResponse {
        harness.actions.openSessionOverlay(session.id.uuidString, window: nil, options: ControlSessionOverlayOpenOptions(
            command: "tput colors", cwd: "/tmp", wait: false, sizePercent: nil, backgroundColor: nil, pane: pane, page: page))
    }

    private func claimant(for session: Session, leads: [UUID]) async throws -> Viewer {
        let viewer = try await connect(session, mode: .presenter)
        try viewer.send(.leadReport(PresentationLeadReport(leaders: leads)))
        return viewer
    }

    @Test func aViewerTakingTheLeadTakesTheAskAnotherViewerHolds() async throws {
        let session = try newSession()
        let holder = try await presenter(for: session)
        defer { holder.disconnect() }
        let ask = Self.ask()
        #expect(openAsk(ask, on: session).ok)
        _ = await offPool { holder.first { if case .askRequest = $0 { true } else { false } } }
        let leader = try await claimant(for: session, leads: [session.paneIdentity])
        defer { leader.disconnect() }

        let taken = await offPool { leader.first { if case .askRequest = $0 { true } else { false } } }
        guard case .askRequest(let shown)? = taken else { Issue.record("no ask request"); return }
        #expect(shown.id == ask.id && shown.owner == leader.gen)
        #expect(await offPool { holder.first { if case .askDismiss = $0 { true } else { false } } } != nil)
    }

    private func splitSession() throws -> (Session, UUID) {
        let session = try newSession()
        _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on")
        return (session, try #require(session.splitPaneIdentity))
    }

    @Test func anUnclaimedJobReturnsToPendingAndItsOldTokenIsRefusedAfterTheReoffer() async throws {
        let session = try newSession()
        let first = try await presenter(for: session)
        #expect(openOverlay(on: session).ok)
        let offered = await offPool { first.first { if case .overlayRequest = $0 { true } else { false } } }
        guard case .overlayRequest(let old)? = offered, let oldToken = old.token else { Issue.record("no offer"); return }

        first.disconnect()
        let withdrawn = await eventually { streams.overlayJobs.job(old.job)?.state == .unpresented }
        #expect(withdrawn)
        #expect(streams.claimJobStream(old.job, token: oldToken).ok == false)
        let next = try await presenter(for: session)
        defer { next.disconnect() }

        let reoffered = await offPool { next.first { if case .overlayRequest = $0 { true } else { false } } }
        guard case .overlayRequest(let fresh)? = reoffered, let freshToken = fresh.token else { Issue.record("no re-offer"); return }
        #expect(fresh.job == old.job)
        #expect(freshToken != oldToken)
        #expect(streams.claimJobStream(old.job, token: oldToken).ok == false)
        #expect(streams.claimJobStream(old.job, token: freshToken).ok)
    }

    @Test func aClaimedJobKeepsItsHonestOutcomeAcrossPresenterLoss() async throws {
        let session = try newSession()
        let first = try await presenter(for: session)
        #expect(openOverlay(on: session).ok)
        let offered = await offPool { first.first { if case .overlayRequest = $0 { true } else { false } } }
        guard case .overlayRequest(let shown)? = offered else { Issue.record("no offer"); return }
        #expect(streams.claimJobStream(shown.job, token: shown.token).ok)

        await drop(first, from: session)
        let next = try await presenter(for: session)
        defer { next.disconnect() }

        let reoffered = await offPool { next.first(within: 0.5) { if case .overlayRequest = $0 { true } else { false } } }
        #expect(reoffered == nil)
        streams.overlayJobs.helperGone(shown.job)
        #expect(streams.overlayJobs.job(shown.job)?.state == .finished(.unknown))
    }

    private func offeredPage(_ session: Session, to viewer: Viewer) async throws -> PresentationPage? {
        let path = harness.scratch.root + "/page-\(UUID().uuidString).md"
        try Data("# hi".utf8).write(to: URL(fileURLWithPath: path))
        #expect(openOverlay(on: session, page: .markdown(path: path)).ok)
        let offered = await offPool { viewer.first { if case .pageRequest = $0 { true } else { false } } }
        guard case .pageRequest(let page)? = offered else { return nil }
        return page
    }

    @Test func aPageChannelEndingBeforeItsPresenterKeepsThePageForTheNextOne() async throws {
        let session = try newSession()
        let first = try await presenter(for: session)
        let shown = try #require(try await offeredPage(session, to: first))
        let page = try #require(UUID(uuidString: shown.page))
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &pair) == 0)
        #expect(streams.claimPageStream(shown.token).ok)
        streams.adoptPageServeStream(descriptor: pair[0], page: page, token: shown.token)

        close(pair[1])
        let kept = await eventually { session.remoteOverlays.slot(nil)?.owner == nil }
        #expect(kept)
        let withdrawal = await offPool { first.first { if case .pageClose = $0 { true } else { false } } }
        #expect(withdrawal == .pageClose(PresentationPageChange(page: shown.page, reason: PresentationPageChange.channelLost)))
        try first.send(.pageClosed(PresentationPageChange(page: shown.page, reason: PresentationPageChange.channelLost, offer: shown.offer)))
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.remoteOverlays.slot(nil)?.page != nil)
        await drop(first, from: session)
        let next = try await presenter(for: session)
        defer { next.disconnect() }

        let reoffered = await offPool { next.first { if case .pageRequest = $0 { true } else { false } } }
        guard case .pageRequest(let fresh)? = reoffered else { Issue.record("no page re-offer"); return }
        #expect(fresh.page == shown.page)
    }

    @Test func aStaleClaimCannotTakeOrEndTheReofferedPage() async throws {
        let session = try newSession()
        let first = try await presenter(for: session)
        let old = try #require(try await offeredPage(session, to: first))
        let page = try #require(UUID(uuidString: old.page))
        #expect(streams.claimPageStream(old.token).ok)
        first.disconnect()
        let returned = await eventually { session.remoteOverlays.slot(nil)?.owner == nil }
        #expect(returned)
        let next = try await presenter(for: session)
        defer { next.disconnect() }
        let reoffered = await offPool { next.first { if case .pageRequest = $0 { true } else { false } } }
        guard case .pageRequest(let fresh)? = reoffered else { Issue.record("no page re-offer"); return }
        #expect(streams.claimPageStream(fresh.token).ok)
        var stale: [Int32] = [-1, -1], current: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &stale) == 0)
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &current) == 0)
        defer { close(stale[1]); close(current[1]) }

        streams.adoptPageServeStream(descriptor: stale[0], page: page, token: old.token)
        streams.pageClaimUnanswered(page, token: old.token)

        #expect(streams.pageServeStreams[page] == nil)
        #expect(session.remoteOverlays.slot(nil)?.page != nil)
        streams.adoptPageServeStream(descriptor: current[0], page: page, token: fresh.token)
        #expect(streams.pageServeStreams[page] != nil)
    }

    private func clickSession() throws -> Session {
        let session = try newSession()
        session.currentCwd = harness.scratch.root
        return session
    }

    private func write(_ name: String, _ text: String = "# notes\n") throws -> String {
        let path = harness.scratch.root + "/" + name
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    private func click(_ raw: String, on session: Session, pane: UUID? = nil, mode: LinkOpenMode = .overlay,
                       from viewer: Viewer) throws {
        try viewer.send(.linkClick(PresentationLinkClick(raw: raw, pane: pane ?? session.paneIdentity, mode: mode)))
    }

    private func pageRequest(from viewer: Viewer) async -> PresentationPage? {
        let body = await offPool { viewer.first { if case .pageRequest = $0 { true } else { false } } }
        guard case .pageRequest(let page)? = body else { return nil }
        return page
    }

    private func refusal(from viewer: Viewer) async -> RemoteLinkRefusal? {
        let body = await offPool { viewer.first { if case .linkRefused = $0 { true } else { false } } }
        guard case .linkRefused(let refusal)? = body else { return nil }
        return refusal.reason
    }

    @Test func aLogPageWaitsPastAnOlderPresenterAndIsRefusedWhileOnlyItIsConnected() async throws {
        let session = try newSession()
        let options = logOptions(try write("app.log", "one\n"))
        #expect(harness.actions.openSessionOverlay(session.id.uuidString, window: nil, options: options).ok)

        let older = try await presenter(for: session, kinds: Self.olderKinds)
        defer { older.disconnect() }

        #expect(session.remoteOverlays.slot(nil)?.owner == nil)
        #expect(await harness.actions.closeSessionOverlay(session.id.uuidString, window: nil, pane: nil).ok)
        #expect(harness.actions.openSessionOverlay(session.id.uuidString, window: nil, options: options)
            == ControlResponse(ok: false, error: OverlayHtmlError.logRemote))
    }

    private static let olderKinds = PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageTextKind }

    private func logOptions(_ path: String) -> ControlSessionOverlayOpenOptions {
        ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                         page: .text(path: path, line: nil), textLog: TextLog(tail: 20, follow: true))
    }

    private func pageCommand(from viewer: Viewer) async -> PresentationPageCommand? {
        let body = await offPool { viewer.first { if case .pageCommand = $0 { true } else { false } } }
        guard case .pageCommand(let command)? = body else { return nil }
        return command
    }

    private func answer(_ viewer: Viewer, page: PresentationPage, _ action: TextPageAction, text: String,
                        _ state: PresentationTextState) async throws {
        let command = try #require(await pageCommand(from: viewer))
        #expect(TextPageAction(command) == action)
        try viewer.send(.pageResult(PresentationPageResult(page: page.page, seq: command.seq, ok: true, text: text, state: state, offer: page.offer)))
    }

    @Test func aLeadingViewersClickReturnsItsPageAndRefusalToThatViewer() async throws {
        let session = try clickSession()
        let holder = try await presenter(for: session)
        defer { holder.disconnect() }
        let leader = try await connect(session, mode: .presenter)
        defer { leader.disconnect() }
        try leader.send(.leadReport(PresentationLeadReport(leaders: [session.paneIdentity])))
        let path = try write("notes.md")

        try click("./gone.md", on: session, from: leader)
        #expect(await refusal(from: leader) == .notFound)
        try click("./notes.md", on: session, from: leader)

        let page = try #require(await pageRequest(from: leader))
        #expect(page.source == .markdown(path: path))
        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.clicked == true)
    }

    @Test func aClickToSaveIsOfferedItsFileWhateverItsSizeOrTypeAndNeverAPage() async throws {
        let session = try clickSession()
        let viewer = try await presenter(for: session)
        defer { viewer.disconnect() }
        let size = MarkdownPage.maxBytes + 1
        _ = try write("long.md", String(repeating: "a", count: size))
        let huge = try write("huge.zip")
        #expect(truncate(huge, off_t(LinkPolicy.saveBytes + 1)) == 0)
        let save = { (raw: String) in
            try viewer.send(.linkClick(PresentationLinkClick(raw: raw, pane: session.paneIdentity, mode: .overlay, click: UUID(), save: true)))
        }

        try save("./long.md")
        let body = await offPool { viewer.first { if case .linkSnapshot = $0 { true } else { false } } }
        guard case .linkSnapshot(let snapshot)? = body else { Issue.record("no file offered"); return }
        #expect(snapshot.name == "long.md")
        #expect(snapshot.size == size)
        try save("./huge.zip")
        #expect(await refusal(from: viewer) == .tooLarge)
        #expect(session.remoteOverlays.slot(nil)?.page == nil)
    }

    // a file replaced by a larger one after its offer was saved cut off at the offered size
    @Test func anOfferedFileIsCopiedAsMeasuredThoughItWasReplacedRecreatedOrGrew() async throws {
        let session = try clickSession()
        let viewer = try await presenter(for: session)
        defer { viewer.disconnect() }
        let replaced = URL(fileURLWithPath: try write("build.zip", "old build"))
        let recreated = URL(fileURLWithPath: try write("dist.zip", "old dist"))
        let grown = try write("app.log", "one\n")

        let build = try await offeredFile("./build.zip", on: session, to: viewer)
        try Data("a new and larger build".utf8).write(to: replaced, options: .atomic)
        #expect(try await copied(build) == .file(Data("old build".utf8)))

        let dist = try await offeredFile("./dist.zip", on: session, to: viewer)
        try FileManager.default.removeItem(at: recreated)
        try Data("a new and larger dist".utf8).write(to: recreated)
        #expect(try await copied(dist) == .file(Data("old dist".utf8)))

        let log = try await offeredFile("./app.log", on: session, to: viewer)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: grown))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("two\n".utf8))
        try handle.close()
        #expect(try await copied(log) == .file(Data("one\n".utf8)))
    }

    private func offeredFile(_ raw: String, on session: Session, to viewer: Viewer) async throws -> PresentationLinkSnapshot {
        let click = UUID()
        try viewer.send(.linkClick(PresentationLinkClick(raw: raw, pane: session.paneIdentity, mode: .overlay, click: click, save: true)))
        let body = await offPool { viewer.first { if case .linkSnapshot(let offer) = $0 { offer.click == click } else { false } } }
        guard case .linkSnapshot(let offer)? = body else { throw POSIXError(.ENOENT) }
        return offer
    }

    private func copied(_ offer: PresentationLinkSnapshot) async throws -> LogClient.Answer {
        let claim = try #require(streams.claimPageStream(offer.token).result?.id.flatMap(UUID.init(uuidString:)))
        var pair: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &pair) == 0)
        let client = LogClient(fd: pair[1])
        streams.adoptPageServeStream(descriptor: pair[0], page: claim, token: offer.token)
        try client.send(.resource(id: 1, path: offer.name))
        return await offPool { client.answer(1) }
    }

    final class LogClient: @unchecked Sendable {
        enum Answer: Equatable, Sendable {
            case tail(BoundedFile.TailRead)
            case file(Data)
            case unchanged
            case failure(String)
            case closed
        }

        private let fd: Int32
        private var buffer = Data()

        init(fd: Int32) {
            var wait = timeval(tv_sec: 60, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            self.fd = fd
        }

        deinit { close(fd) }

        func send(_ frame: PageServeFrame) throws {
            let line = try PageServeCodec.encode(frame)
            _ = line.withUnsafeBytes { UnixSocket.write(fd, $0.baseAddress!, $0.count) }
        }

        func frame() -> PageServeFrame? {
            while true {
                if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = Data(buffer[buffer.startIndex..<newline])
                    buffer.removeSubrange(buffer.startIndex...newline)
                    return try? PageServeCodec.decode(line)
                }
                var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }

        func answer(_ id: Int) -> Answer {
            var head: (stamp: BoundedFile.FileStamp, offset: Int)?
            var data = Data()
            while let frame = frame() {
                switch frame {
                case .logUnchanged(id): return .unchanged
                case .logHead(id, let stamp, let offset): head = (stamp, offset)
                case .chunk(id, let bytes): data.append(bytes)
                case .end(id): return head.map { .tail(BoundedFile.TailRead(data: data, offset: $0.offset, stamp: $0.stamp)) } ?? .file(data)
                case .failure(id, let error): return .failure(error)
                default: continue
                }
            }
            return .closed
        }
    }

    private func stamp(_ path: String) throws -> BoundedFile.FileStamp {
        guard case .success(let read?) = BoundedFile.readTail(path: path, maxBytes: 1, unchangedFrom: nil) else {
            throw POSIXError(.EIO)
        }
        return read.stamp
    }
}
