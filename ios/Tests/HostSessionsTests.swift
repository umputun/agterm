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

    private nonisolated static func reply(_ version: String) -> @Sendable (String) -> TestSSHServer.Reply {
        { command in command.contains("version") ? .exit(stdout: version, status: 0) : .stream }
    }

    private func served(_ server: TestSSHServer, kind: Host.Kind?, alerts: DeliveredAlerts = .none) throws -> (HostSessions, HostLink) {
        let host = Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey), kind: kind)
        try store.add(host)
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        let sessions = HostSessions(hostID: host.id, link: link, store: store, defaults: folds, sleep: sleep.sleep, alerts: alerts)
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

    @Test(.timeLimit(.minutes(1))) func anAnswerTravelsOnStandardInputAndItsCommandNamesOnlyThePane() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .exitAfterInput(stdout: #"{"ok":true}"#, status: 0) }
        defer { server.stop() }
        let host = Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey), kind: .mac)
        try store.add(host)
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        let sessions = HostSessions(hostID: host.id, link: link, store: store, defaults: folds, sleep: sleep.sleep, alerts: .none)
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

    @Test(.timeLimit(.minutes(1))) func aSnoozedSessionOpensOnlyAfterItsHostEndsTheSnooze() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            if command.contains("version") { return .exit(stdout: Self.macVersion, status: 0) }
            if command.contains("unsnooze") { return .exit(stdout: #"{"ok":false,"error":"no such session"}"#, status: 1) }
            return .stream
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let window = Self.windows(1)[0]
        let held = Make.session("held", snooze: SnoozeWire(until: Date().timeIntervalSince1970 + 3600, mode: SnoozeWakeMode.quiet.rawValue))
        link.start()
        await list(server, [window])
        await answer(server, window, [Make.workspace("w", [held])])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })
        var opened = false

        sessions.reach(held.id, window: window.id) { opened = true }

        #expect(await eventually { sessions.notice == "no such session" })
        #expect(!opened && !sessions.waking)
        #expect(server.seen.commands.contains { $0.contains("unsnooze") && $0.contains(held.id.uuidString) })
        link.suspend()
    }

    @Test(.timeLimit(.minutes(1))) func aCreatedSessionOpensOnceItsCatalogShowsItLiveAndTheMacKeepsItsSelection() async throws {
        let made = UUID()
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            if command.contains("version") { return .exit(stdout: Self.macVersion, status: 0) }
            if command.contains("--parent") { return .exit(stdout: #"{"ok":true,"result":{"id":"\#(made.uuidString)"}}"#, status: 0) }
            return .stream
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let window = Self.windows(1)[0]
        let parent = Make.session("parent")
        let workspace = Make.workspace("w", [parent])
        link.start()
        await list(server, [window])
        await answer(server, window, [workspace])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })

        async let created = sessions.create(.companion(parent.id), window: window.id)
        #expect(await eventually { server.seen.commands.contains { $0.contains("--parent") } })
        let pane = CatalogPane(identity: UUID(), daemon: "d", endpoint: ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx"))
        server.emit(Make.text([
            .window(window.id, .delta(epoch: "e1", rev: 2, change: .sessionAdded(Make.session("child", id: made, parent: parent.id),
                                                                              workspace: workspace.id, index: 1))),
            .window(window.id, .delta(epoch: "e1", rev: 3, change: .paneAdded(pane, session: made))),
        ]))

        #expect(await created == .created(made, window: window.id))
        let command = try #require(server.seen.commands.first { $0.contains("--parent") })
        #expect(command.contains("--window") && command.contains(window.id.uuidString) && command.contains("--no-select"))
        link.suspend()
    }

    @Test(.timeLimit(.minutes(1))) func aCompanionCreatedUnderASnoozedParentStaysUnopenedAndKeepsTheSnooze() async throws {
        let made = UUID()
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            if command.contains("version") { return .exit(stdout: Self.macVersion, status: 0) }
            if command.contains("--parent") { return .exit(stdout: #"{"ok":true,"result":{"id":"\#(made.uuidString)"}}"#, status: 0) }
            return .stream
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let window = Self.windows(1)[0]
        let snooze = SnoozeWire(until: Date().timeIntervalSince1970 + 3600, mode: SnoozeWakeMode.quiet.rawValue)
        let parent = Make.session("parent", snooze: snooze)
        let workspace = Make.workspace("w", [parent])
        link.start()
        await list(server, [window])
        await answer(server, window, [workspace])
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })

        async let created = sessions.create(.companion(parent.id), window: window.id)
        #expect(await eventually { server.seen.commands.contains { $0.contains("--parent") } })
        let pane = CatalogPane(identity: UUID(), daemon: "d", endpoint: ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx"))
        server.emit(Make.text([
            .window(window.id, .delta(epoch: "e1", rev: 2, change: .sessionAdded(Make.session("child", id: made, parent: parent.id),
                                                                              workspace: workspace.id, index: 1))),
            .window(window.id, .delta(epoch: "e1", rev: 3, change: .paneAdded(pane, session: made))),
        ]))

        #expect(await created == .createdSnoozed)
        #expect(!server.seen.commands.contains { $0.contains("unsnooze") })
        link.suspend()
    }

    @Test(.timeLimit(.minutes(1))) func flaggingNamesTheStateTheMenuOfferedAndTheSessionsWindow() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            if command.contains("version") { return .exit(stdout: Self.macVersion, status: 0) }
            if command.contains("flag") { return .exit(stdout: #"{"ok":true}"#, status: 0) }
            return .stream
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        link.start()
        #expect(await eventually { link.state == .connected })
        let session = UUID(), window = UUID()

        #expect(await sessions.flag(session, on: true, window: window) == .done)
        #expect(await sessions.flag(session, on: false, window: window) == .done)

        let flags = server.seen.commands.filter { $0.contains("flag") }.map { $0.filter { !"'\\\"".contains($0) } }
        #expect(flags.count == 2)
        #expect(flags.first?.contains("session flag on --target \(session.uuidString) --window \(window.uuidString)") == true)
        #expect(flags.last?.contains("session flag off --target \(session.uuidString) --window \(window.uuidString)") == true)
        link.suspend()
    }

    @Test(.timeLimit(.minutes(1))) func aCloseSendsExactlyTheCompanionsTheUserConfirmedEvenWhenThereAreNone() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { command in
            if command.contains("version") { return .exit(stdout: Self.macVersion, status: 0) }
            if command.contains("--expect-companions") { return .exit(stdout: #"{"ok":true}"#, status: 0) }
            return .stream
        }
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        let window = Self.windows(1)[0]
        let alone = Make.session("alone")
        let parent = Make.session("parent")
        let companion = Make.session("companion", parent: parent.id)
        let versions = CatalogVersions(server: "1", protocolVersion: 1, catalog: CatalogCodec.version, checkedClose: true)
        let snapshot = CatalogSnapshot(epoch: "e1", rev: 1, catalogID: UUID(), versions: versions,
                                       workspaces: [Make.workspace("w", [alone, parent, companion])])
        link.start()
        await list(server, [window])
        #expect(await eventually { asks(server, window) == 1 })
        server.emit(Make.text([.window(window.id, Make.hello()), .window(window.id, .snapshot(snapshot))]))
        #expect(await eventually { sessions.catalogs.allSatisfy(\.fresh) })

        let lone = try #require(sessions.closing(alone.id, window: window.id))
        #expect(await sessions.close(lone) == .done)
        let group = try #require(sessions.closing(parent.id, window: window.id))
        let unseen = Make.session("unseen", parent: parent.id)
        let added = CatalogChange.sessionAdded(unseen, workspace: snapshot.workspaces[0].id, index: 3)
        server.emit(Make.text([.window(window.id, .delta(epoch: "e1", rev: 2, change: added))]))
        #expect(await eventually { sessions.closing(parent.id, window: window.id)?.companions.count == 2 })
        #expect(await sessions.close(group) == .done)

        let closes = server.seen.commands.filter { $0.contains("--expect-companions") }
        #expect(closes.count == 2)
        #expect(closes.first?.contains(#"--expect-companions'\'' '\'''\'' '\''--json"#) == true)
        #expect(closes.last?.contains("--expect-companions=\(companion.id.uuidString)'\\''") == true)
        #expect(closes.last?.contains(unseen.id.uuidString) == false)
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
        guard let start = command.range(of: ZmxLeadAttachment.nonceVariable + "=") else { return .stream }
        let nonce = command[start.upperBound...].prefix { !" '\"".contains($0) }
        return .streamWith("\u{1b}]2;zmx-role;\(nonce):leader:1\u{07}$ ")
    }

    @Test(arguments: [true, false], [true, false])
    func aSwitchStillLeavingSettlesIntoTheSceneTheAppIsIn(front: Bool, leaveWaitsFirst: Bool) async throws {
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
        let leave = { Task { await sessions.leaveForBackground(while: { !front }) } }
        let resume = { Task { await next.resume() } }
        let waits = leaveWaitsFirst ? [leave(), resume()] : [resume(), leave()]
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
