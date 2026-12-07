import agtermCore
import Foundation
import NIOConcurrencyHelpers
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct HostSessionsTests {
    typealias Make = CatalogFixture
    let keys = FakeKeys()
    let sleep = ManualSleep()
    let store = HostStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString).json"))
    let folds = UserDefaults(suiteName: "sessions-\(UUID().uuidString)") ?? .standard

    nonisolated static let macVersion = #"{"ok":true,"result":{"macCatalog":{"server":"1","protocol":1,"catalog":1,"windows":true}}}"#
    nonisolated static let olderMacVersion = #"{"ok":true,"result":{"macCatalog":{"server":"1","protocol":1,"catalog":1}}}"#
    nonisolated static let serverVersion = #"{"ok":true,"result":{"versions":{"server":"1","protocol":1,"catalog":1}}}"#

    private nonisolated static func reply(_ version: String) -> @Sendable (String) -> TestSSHServer.Reply {
        { command in command.contains("version") ? .exit(stdout: version, status: 0) : .stream }
    }

    private func served(_ server: TestSSHServer, kind: Host.Kind?, alerts: DeliveredAlerts = .none) throws -> (HostSessions, HostLink) {
        let host = Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey), kind: kind)
        try store.add(host)
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        let sessions = HostSessions(hostID: host.id, link: link, store: store, folds: folds, sleep: sleep.sleep, alerts: alerts)
        link.onConnected = { sessions.connected() }
        return (sessions, link)
    }

    private static func windows(_ count: Int) -> [CatalogWindowEntry] {
        (1...count).map { CatalogWindowEntry(id: UUID(), name: "w\($0)") }
    }

    private func asks(_ server: TestSSHServer, _ window: CatalogWindowEntry) -> Int {
        String(decoding: server.seen.stdin, as: UTF8.self).split(separator: "\n").filter { line in
            guard case .window(let id, .hello)? = try? CatalogCodec.decode(Data(line.utf8)) else { return false }
            return id == window.id
        }.count
    }

    private func list(_ server: TestSSHServer, _ windows: [CatalogWindowEntry]) async {
        #expect(await eventually { server.streamsOpened >= 1 })
        server.emit(Make.text([.hello(CatalogHello(version: CatalogCodec.version, versions: Make.versions)), .windows(windows)]))
    }

    private func answer(_ server: TestSSHServer, _ window: CatalogWindowEntry, ask: Int = 1, _ workspaces: [CatalogWorkspace]) async {
        #expect(await eventually { asks(server, window) == ask })
        server.emit(Make.text([.window(window.id, Make.hello()), .window(window.id, .snapshot(Make.snapshot(workspaces)))]))
    }

    @Test func agtermServerServesOneCatalogWhoseWorstStatusIsTheSummary() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.serverVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)

        link.start()
        #expect(await eventually { sessions.catalogs.count == 1 && server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [Make.session("a", status: .blocked)])]))]))

        #expect(await eventually { sessions.summary == HostSessions.Summary(windows: nil, worst: .blocked, partial: false) })
        #expect(sessions.catalogs[0].window == nil)
        link.suspend()
    }

    @Test func aMacServesEveryWindowOnOneStreamInItsWindowOrder() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(7)

        link.start()
        await list(server, open)
        #expect(await eventually { sessions.availability == .serving && sessions.summary.partial })
        for (index, window) in open.enumerated() {
            await answer(server, window, [Make.workspace(window.name, [Make.session("s", status: index == 6 ? .blocked : .active)])])
        }

        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })
        #expect(sessions.catalogs.map(\.name) == open.map(\.name))
        #expect(sessions.summary == HostSessions.Summary(windows: 7, worst: .blocked, partial: false))
        #expect(server.streamsOpened == 1)
        link.suspend()
    }

    @Test(arguments: [true, false])
    func changeTimesAreReportedOnlyOnceACatalogSaysItCarriesThem(carries: Bool) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.serverVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)
        link.start()
        #expect(await eventually { server.streamsOpened == 1 })
        #expect(sessions.reportsChangeTimes == nil)
        var snapshot = Make.snapshot([Make.workspace("w", [])])
        snapshot.versions.statusSince = carries

        server.emit(Make.text([Make.hello(), .snapshot(snapshot)]))

        #expect(await eventually { sessions.reportsChangeTimes == carries })
        link.suspend()
    }

    @Test func aMacWithNoOpenWindowsOfItsOwnSaysSo() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)

        link.start()
        await list(server, [])

        #expect(await eventually { sessions.availability == .noOpenWindows })
        #expect(sessions.catalogs.isEmpty)
        #expect(sessions.summary == HostSessions.Summary(windows: 0, worst: nil, partial: false))
        link.suspend()
    }

    @Test func aMacWithoutTheAllWindowsStreamIsAskedToUpdate() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.olderMacVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)

        link.start()

        #expect(await eventually { sessions.availability == .cannotServe("Update agterm on studio to see its sessions here") })
        #expect(server.streamsOpened == 0)
        link.suspend()
    }

    @Test func aHostThatDoesNotAnswerTheVersionProbeSaysSo() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            command.contains("version") ? .exit(stdout: "", status: 255) : .stream
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: nil)

        link.start()

        #expect(await eventually { sessions.availability == .unanswered })
        #expect(sessions.catalogs.isEmpty)
        #expect(sessions.summary == HostSessions.Summary(windows: nil, worst: nil, partial: false))
        link.suspend()
    }

    @Test(arguments: [(Self.serverVersion, Host.Kind?.some(.server)), (#"{"ok":true,"result":{}}"#, nil)])
    func aHostOfUnknownKindIsAskedAndOneThatCannotServeSaysSo(version: String, kind: Host.Kind?) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(version))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: nil)

        link.start()

        if let kind {
            #expect(await eventually { sessions.catalogs.count == 1 })
            #expect(store.hosts.first?.kind == kind)
        } else {
            #expect(await eventually { sessions.availability == .cannotServe("studio cannot serve its sessions; update agterm there or run agterm-server") })
            #expect(sessions.catalogs.isEmpty)
        }
        link.suspend()
    }

    @Test func aSplitSessionWithOneHeldPaneOpensItsRunningPane() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.serverVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)
        link.start()
        #expect(await eventually { sessions.catalogs.count == 1 && server.streamsOpened == 1 })
        let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        var session = Make.session("split")
        session.panes = [CatalogPane(identity: UUID(), daemon: "agterm-a", endpoint: endpoint, held: true),
                         CatalogPane(identity: UUID(), daemon: "agterm-b", endpoint: endpoint)]
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [session])]))]))
        #expect(await eventually { sessions.catalogs[0].snapshot != nil })

        let pane = sessions.openPane(session.id, window: nil)

        #expect(pane?.pane.identity == session.panes[1].identity)
        link.suspend()
    }

    @Test func needsYouListsEveryWindowsWaitingRowsInWindowOrderAndEachOpensInItsWindow() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(3)
        let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        var two = Make.session("two", status: .blocked)
        var three = Make.session("three", status: .blocked)
        two.panes = [CatalogPane(identity: UUID(), daemon: "agterm-a", endpoint: endpoint)]
        three.panes = [CatalogPane(identity: UUID(), daemon: "agterm-b", endpoint: endpoint)]
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [Make.session("calm")])])
        await answer(server, open[1], [Make.workspace("w", [two])])
        await answer(server, open[2], [Make.workspace("w", [three])])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })

        #expect(sessions.waiting.map(\.name) == ["two", "three"])
        #expect(sessions.waiting.map(\.window) == [open[1].id, open[2].id])
        #expect(sessions.waiting.map(\.windowName) == ["w2", "w3"])
        #expect(sessions.openPane(three.id, window: open[0].id) == nil)
        let pane = sessions.openPane(three.id, window: open[2].id)
        #expect(pane?.sessionID == three.id)
        #expect(pane?.window == open[2].id)
        link.suspend()
    }

    @Test func aQuestionFollowsItsWindowsCatalogThroughAReconnectAndItsClosing() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(2)
        let book = HeldQuestions()
        var session = Make.session("asking")
        book.hold(PendingAsk(id: "q1", title: "Pick", buttons: [ControlAskButton(id: "send", label: "Send")]),
                  session: session.id, pane: UUID(), window: open[1].id)
        session.fields.question = book.catalogQuestion(forSession: session.id)
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [])])
        await answer(server, open[1], [Make.workspace("w", [session])])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })
        #expect(sessions.question(for: session.id, window: open[1].id) == .current(session.fields.question))
        #expect(sessions.question(for: session.id, window: open[0].id) == .current(nil))

        server.endStreams()
        #expect(await eventually { sessions.question(for: session.id, window: open[1].id) == .reconnecting })
        #expect(await eventually { sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)) })
        sleep.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        #expect(await eventually { server.streamsOpened == 2 })
        await list(server, open)
        await answer(server, open[0], ask: 2, [Make.workspace("w", [])])
        await answer(server, open[1], ask: 2, [Make.workspace("w", [session])])
        #expect(await eventually { sessions.question(for: session.id, window: open[1].id) == .current(session.fields.question) })

        server.emit(Make.text([.windows([open[0]])]))
        #expect(await eventually { sessions.question(for: session.id, window: open[1].id) == .windowClosed })
        server.emit(Make.text([.window(open[0].id, .refused(reason: "window w1 cannot be served", final: true))]))
        #expect(await eventually { sessions.question(for: session.id, window: open[0].id) == .unavailable("window w1 cannot be served") })
        link.suspend()
    }

    @Test func aMacThatServedBeforeKeepsItsStreamWhenTheVersionProbeGoesUnanswered() async throws {
        let answers = NIOLockedValueBox(true)
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            guard command.contains("version") else { return .stream }
            return answers.withLockedValue { $0 } ? .exit(stdout: Self.macVersion, status: 0) : .exit(stdout: "", status: 255)
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(1)
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [])])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })

        sessions.pause()
        answers.withLockedValue { $0 = false }
        sessions.connected()

        #expect(await eventually { server.streamsOpened == 2 })
        #expect(sessions.availability == .serving)
        link.suspend()
    }

    @Test func aFreshLookupWaitsForItsWindowsNewSnapshotOrTheWindowLeavingTheList() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(2)
        let kept = Make.session("kept")
        let closing = Make.session("closing")
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [kept])])
        await answer(server, open[1], [Make.workspace("w", [closing])])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })

        async let found = sessions.lookup(kept.id, window: open[0].id, fresh: true)
        await answer(server, open[0], ask: 2, [Make.workspace("w", [kept])])
        guard case .found(let session) = await found else { Issue.record("kept was not found"); return }
        #expect(session.id == kept.id)

        async let missing = sessions.lookup(closing.id, window: open[1].id, fresh: true)
        #expect(await eventually { asks(server, open[1]) == 2 })
        server.emit(Make.text([.windows([open[0]])]))
        guard case .missing = await missing else { Issue.record("closing was not reported missing"); return }
        guard case .missing = await sessions.lookup(closing.id, window: open[1].id, fresh: true) else {
            Issue.record("a lookup after the window closed was not reported missing")
            return
        }
        link.suspend()
    }

    @Test func foldsAreKeptPerWindowAndAWholeSnapshotDropsWorkspacesItNoLongerHas() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(2)
        let (kept, dropped, other) = (UUID(), UUID(), UUID())
        link.start()
        await list(server, open)
        sessions.toggleFold(kept, window: open[0].id)
        sessions.toggleFold(dropped, window: open[0].id)
        sessions.toggleFold(other, window: open[1].id)
        sessions.toggleWindowFold(open[1].id)
        #expect(sessions.folded == [kept, dropped, other])

        await answer(server, open[0], [Make.workspace("w", id: kept, [])])

        #expect(await eventually { sessions.folded == [kept, other] })
        let reopened = HostSessions(hostID: sessions.hostID, link: link, store: store, folds: folds, sleep: sleep.sleep)
        #expect(reopened.foldedWindows == [open[1].id])
        link.suspend()
    }

    @Test func pauseEndsEveryStreamAndKeepsTheLastCatalog() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.serverVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)
        link.start()
        #expect(await eventually { server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [])]))]))
        #expect(await eventually { sessions.catalogs.first?.fresh == true })

        sessions.pause()

        #expect(await eventually { server.seen.channelCloses == 1 })
        #expect(sessions.catalogs.first?.fresh == false)
        #expect(sessions.catalogs.first?.snapshot != nil)
        link.suspend()
    }

    @Test(arguments: [
        (Int32(0), #"{"ok":true}"#, HostSessions.QuestionReply.accepted),
        (Int32(1), #"{"ok":false,"error":"question ended"}"#, .ended),
        (Int32(1), #"{"ok":false,"error":"answer does not fit the question"}"#, .failed("answer does not fit the question")),
        (Int32(-1), "", .unanswered),
        (Int32(127), "", .failed("The host refused the answer.")),
    ])
    func anAnswersReplyIsReadFromTheHostsJSON(status: Int32, stdout: String, reply: HostSessions.QuestionReply) {
        #expect(HostSessions.questionReply(status: status, stdout: stdout) == reply)
    }

    @Test func anAnswerTravelsOnStandardInputAndItsCommandNamesOnlyThePane() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .exit(stdout: #"{"ok":true}"#, status: 0) }
        defer { server.stop() }
        let host = Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey), kind: .mac)
        try store.add(host)
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        let sessions = HostSessions(hostID: host.id, link: link, store: store, folds: folds, sleep: sleep.sleep, alerts: .none)
        link.start()
        #expect(await eventually { link.state == .connected })
        let pane = UUID()
        let answer = PresentationAskAnswer(id: "q1", owner: 0, button: "send", text: "it's \"mine\"; echo hi", selected: [])

        #expect(await sessions.answerQuestion(answer, pane: pane) == .accepted)

        let command = try #require(server.seen.commands.first)
        #expect(command.contains("question") && command.contains("answer") && command.contains("--pane-id")
                && command.contains(pane.uuidString))
        #expect(!command.contains("mine") && !command.contains("q1") && !command.contains("send"))
        #expect(try JSONDecoder().decode(PresentationAskAnswer.self, from: server.seen.stdin) == answer)
        link.suspend()
    }

    @Test func aTappedAlertWaitsForAFreshCatalogThenLandsOnItsSession() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(1)
        let waiting = Make.session("build", status: .blocked)
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [waiting])])

        async let target = sessions.target(of: PushAlert(host: sessions.hostID, window: open[0].id, session: waiting.id, pane: UUID()))
        await answer(server, open[0], ask: 2, [Make.workspace("w", [waiting])])

        #expect(await target == .session)
        link.suspend()
    }

    @Test func aTappedAlertOnAHostThatNeverSaysWhatItServesStaysOnTheListOnceItsWaitEnds() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, _) = try served(server, kind: nil)

        async let target = sessions.target(of: PushAlert(host: sessions.hostID, window: UUID(), session: UUID(), pane: UUID()))
        #expect(await eventually { sleep.pending.contains(HostSessions.tapWait) })
        sleep.fire(HostSessions.tapWait)

        #expect(await target == .list)
    }

    @Test func aCancelledTapStopsWaitingAndAnswersTheList() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let (sessions, _) = try served(server, kind: nil)

        let tap = Task { await sessions.target(of: PushAlert(host: sessions.hostID, window: UUID(), session: UUID(), pane: UUID())) }
        #expect(await eventually { sleep.pending.contains(HostSessions.tapWait) })
        tap.cancel()

        #expect(await tap.value == .list)
    }

    @Test func eachMacWindowListClearsTheDeliveredAlertsOfWindowsItNoLongerHas() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let cleared = ClearedAlerts()
        let alerts = DeliveredAlerts(clear: { _, _, _, _ in }, unlisted: { cleared.unlisted.append(($0, $1)) })
        let (sessions, link) = try served(server, kind: .mac, alerts: alerts)
        let open = Self.windows(2)
        link.start()
        await list(server, open)
        #expect(await eventually { cleared.unlisted.count == 1 })

        server.emit(Make.text([.windows([open[0]])]))

        #expect(await eventually { cleared.unlisted.count == 2 })
        #expect(cleared.unlisted.map(\.windows) == [Set(open.map(\.id)), [open[0].id]])
        #expect(cleared.unlisted.allSatisfy { $0.host == sessions.hostID })
        link.suspend()
    }

    @Test func aMacChangeClearsTheDeliveredAlertsOnlyWhenTheWaitingSessionsChange() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.macVersion))
        defer { server.stop() }
        let cleared = ClearedAlerts()
        let (_, link) = try served(server, kind: .mac, alerts: DeliveredAlerts { cleared.calls.append(.init(host: $0, window: $1, kind: $2, waiting: $3)) })
        let open = Self.windows(1)
        let blocked = Make.session("build", status: .blocked)
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [blocked])])
        #expect(await eventually { cleared.calls.count == 1 })
        var renamed = blocked.fields
        renamed.name = "renamed"
        var settled = renamed
        settled.status = nil

        server.emit(Make.text([.window(open[0].id, .delta(epoch: "e1", rev: 2, change: .sessionChanged(renamed))),
                               .window(open[0].id, .delta(epoch: "e1", rev: 3, change: .sessionChanged(settled)))]))

        #expect(await eventually { cleared.calls.count == 2 })
        #expect(cleared.calls.map(\.waiting) == [[blocked.id], []])
        link.suspend()
    }

    @Test func aWholeSnapshotClearsTheDeliveredAlertsOfSessionsNoLongerWaiting() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Self.reply(Self.serverVersion))
        defer { server.stop() }
        let cleared = ClearedAlerts()
        let (sessions, link) = try served(server, kind: .server, alerts: DeliveredAlerts { cleared.calls.append(.init(host: $0, window: $1, kind: $2, waiting: $3)) })
        let blocked = Make.session("blocked", status: .blocked)

        link.start()
        #expect(await eventually { server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [blocked, Make.session("done", status: .completed)])]))]))

        #expect(await eventually { !cleared.calls.isEmpty })
        let call = try #require(cleared.calls.last)
        #expect(call.host == sessions.hostID && call.window == nil && call.kind == .server && call.waiting == [blocked.id])
        link.suspend()
    }

    private static func agreement() -> String {
        [
            PresentationFrame(gen: 7, rev: 0, body: .hello(PresentationHello(version: 1,
                kinds: ["status", PresentationHub.leadReportKind, PresentationHub.statusClearKind, PresentationHub.asksOnlyKind], mode: .mirror))),
            PresentationFrame(gen: 7, rev: 1, body: .snapshot(PresentationSnapshot(status: nil, hud: nil))),
        ].compactMap { try? PresentationCodec.encode($0) }.map { String(decoding: $0, as: UTF8.self) }.joined()
    }

    private nonisolated static func leading(_ command: String, agreement: String) -> TestSSHServer.Reply {
        if command.contains("version") { return .exit(stdout: macVersion, status: 0) }
        if command.contains("presence") { return .exit(stdout: #"{"ok":true}"#, status: 0) }
        if command.contains("zmx present") { return .streamWith(agreement) }
        if command.contains("--pane-id") { return .silent }
        guard let start = command.range(of: ZmxLeadAttachment.nonceVariable + "=") else { return .stream }
        let nonce = command[start.upperBound...].prefix { !" '\"".contains($0) }
        return .streamWith("\u{1b}]2;zmx-role;\(nonce):leader:1\u{07}$ ")
    }

    @Test(arguments: [true, false], [true, false])
    func aSwitchStillHandingBackSettlesIntoTheSceneTheAppIsIn(front: Bool, leaveWaitsFirst: Bool) async throws {
        let agreement = Self.agreement()
        let server = try TestSSHServer(accept: [keys.publicKey]) { Self.leading($0, agreement: agreement) }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let open = Self.windows(1)
        let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        var first = Make.session("a"), second = Make.session("b")
        first.panes = [CatalogPane(identity: UUID(), daemon: ZmxSupport.daemonName(for: UUID()), endpoint: endpoint)]
        second.panes = [CatalogPane(identity: UUID(), daemon: ZmxSupport.daemonName(for: UUID()), endpoint: endpoint)]
        link.start()
        await list(server, open)
        await answer(server, open[0], [Make.workspace("w", [first, second])])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })
        let shown = try #require(sessions.openPane(first.id, window: open[0].id))
        shown.grid(cols: 60, rows: 20)
        #expect(await eventually { sleep.fire(PaneSession.quiet); return shown.inputOpen })

        let next = try #require(sessions.openPane(second.id, window: open[0].id))
        next.grid(cols: 60, rows: 20)
        #expect(await eventually { server.seen.commands.contains { $0.contains("lead") && $0.contains("--pane-id") } })
        let leave = { Task { await sessions.leaveForBackground(while: { !front }) } }
        let resume = { Task { await sessions.resume(while: { front }) } }
        let waits = leaveWaitsFirst ? [leave(), resume()] : [resume(), leave()]
        await settle()
        sleep.fire(PaneSession.handBack)
        for wait in waits { await wait.value }

        if front {
            #expect(await eventually { sleep.fire(PaneSession.quiet); return next.inputOpen })
            #expect(server.seen.commands.contains { $0.contains(second.panes[0].daemon) && $0.contains(ZmxLeadAttachment.claimVariable + "=1") })
        } else {
            #expect(!(await eventually(2) { sleep.fire(PaneSession.quiet); return next.inputOpen }))
        }
        link.suspend()
    }
}

@MainActor
final class ClearedAlerts {
    struct Call {
        let host: UUID, window: UUID?, kind: Host.Kind, waiting: Set<UUID>
    }

    var calls: [Call] = []
    var unlisted: [(host: UUID, windows: Set<UUID>)] = []
}
