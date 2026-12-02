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

    struct Listed {
        var id = UUID()
        let name: String
        var open = true
        var remote = false
    }

    final class Mac: Sendable {
        let version: String
        private let listed = NIOLockedValueBox<String>("")

        init(version: String) { self.version = version }

        func list(_ windows: [Listed]) {
            let nodes = windows.map { window in
                #"{"id":"\#(window.id.uuidString)","name":"\#(window.name)","open":\#(window.open),"active":false"#
                    + (window.remote ? #","remote":{"host":"other"}}"# : "}")
            }
            listed.withLockedValue { $0 = #"{"ok":true,"result":{"windows":["# + nodes.joined(separator: ",") + "]}}" }
        }

        func failList() {
            listed.withLockedValue { $0 = "" }
        }

        func reply(_ command: String) -> TestSSHServer.Reply {
            if command.contains("version") { return .exit(stdout: version, status: 0) }
            if command.contains("window") { return .exit(stdout: listed.withLockedValue { $0 }, status: 0) }
            return .stream
        }
    }

    nonisolated static let macVersion = #"{"ok":true,"result":{"macCatalog":{"server":"1","protocol":1,"catalog":1}}}"#
    nonisolated static let serverVersion = #"{"ok":true,"result":{"versions":{"server":"1","protocol":1,"catalog":1}}}"#

    private func served(_ server: TestSSHServer, kind: Host.Kind?) throws -> (HostSessions, HostLink) {
        let host = Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey), kind: kind)
        try store.add(host)
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        let sessions = HostSessions(hostID: host.id, link: link, store: store, folds: folds, sleep: sleep.sleep)
        link.onConnected = { sessions.connected() }
        return (sessions, link)
    }

    private static func windows(_ count: Int) -> [Listed] {
        (1...count).map { Listed(name: "w\($0)") }
    }

    @Test func agtermServerServesOneCatalogWhoseWorstStatusIsTheSummary() async throws {
        let mac = Mac(version: Self.serverVersion)
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)

        link.start()
        #expect(await eventually { sessions.feeds.count == 1 && server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [Make.session("a", status: .blocked)])]))]))

        #expect(await eventually { sessions.summary == HostSessions.Summary(windows: nil, worst: .blocked, partial: false) })
        #expect(sessions.feeds[0].window == nil)
        link.suspend()
    }

    @Test func aMacWithMoreThanFiveWindowsWatchesFiveAndASixthTakesTheLeastRecentSlot() async throws {
        let mac = Mac(version: Self.macVersion)
        let open = Self.windows(7)
        mac.list(open + [Listed(name: "closed", open: false), Listed(name: "mirror", remote: true)])
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)

        link.start()
        #expect(await eventually { sessions.feeds.count == 5 })
        #expect(sessions.windows.map(\.name) == open.map(\.name))
        #expect(sessions.selected == open[0].id)
        #expect(sessions.feeds.map(\.window) == open.prefix(5).map(\.id))
        #expect(sessions.summary.partial)

        sessions.select(open[6].id)
        #expect(sessions.feeds.map(\.window) == [open[6].id, open[0].id, open[1].id, open[2].id, open[3].id])
        sessions.select(open[5].id)
        #expect(sessions.feeds.map(\.window) == [open[5].id, open[6].id, open[0].id, open[1].id, open[2].id])
        link.suspend()
    }

    @Test func aMacWithNoOpenWindowsOfItsOwnSaysSo() async throws {
        let mac = Mac(version: Self.macVersion)
        mac.list([Listed(name: "closed", open: false), Listed(name: "mirror", remote: true)])
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)

        link.start()

        #expect(await eventually { sessions.availability == .noOpenWindows })
        #expect(sessions.feeds.isEmpty)
        #expect(sessions.selected == nil)
        #expect(sessions.summary == HostSessions.Summary(windows: 0, worst: nil, partial: false))
        link.suspend()
    }

    @Test func aWindowRefusedAsClosedListsTheWindowsAgainAndMovesTheSelection() async throws {
        let mac = Mac(version: Self.macVersion)
        let open = Self.windows(2)
        mac.list(open)
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        link.start()
        #expect(await eventually { sessions.feeds.count == 2 && sessions.selected == open[0].id && server.streamsOpened == 2 })

        mac.list([open[1]])
        server.emit(Make.text([.refused(reason: "the window closed", final: false)]))

        #expect(await eventually { sessions.windows.map(\.id) == [open[1].id] })
        #expect(sessions.selected == open[1].id)
        #expect(sessions.feeds.map(\.window) == [open[1].id])
        link.suspend()
    }

    @Test func aWindowRefusedAsClosedButOpenAgainWhenListedIsSubscribedAgain() async throws {
        let mac = Mac(version: Self.macVersion)
        mac.list(Self.windows(2))
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        link.start()
        #expect(await eventually { sessions.feeds.count == 2 && server.streamsOpened == 2 })

        server.emit(Make.text([.refused(reason: "the window closed", final: false)]))

        #expect(await eventually { server.streamsOpened == 4 })
        #expect(sessions.feeds.allSatisfy { !$0.idle })
        link.suspend()
    }

    @Test func aFailedRelistKeepsTheOldWindowsAndReopensTheirFeedsOnAReconnect() async throws {
        let mac = Mac(version: Self.macVersion)
        let open = Self.windows(2)
        mac.list(open)
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        link.start()
        #expect(await eventually { sessions.feeds.count == 2 && server.streamsOpened == 2 })

        sessions.pause()
        #expect(sessions.feeds.filter { !$0.idle }.isEmpty)
        mac.failList()
        sessions.connected()
        #expect(await eventually { sessions.listFailed && sessions.feeds.allSatisfy { !$0.idle } && server.streamsOpened == 4 })
        #expect(sessions.windows.map(\.id) == open.map(\.id))
        #expect(sessions.availability == .serving)
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([]))]))
        #expect(await eventually { sessions.feeds.allSatisfy { $0.fresh } })
        #expect(sessions.summary == HostSessions.Summary(windows: nil, worst: nil, partial: true))

        server.emit(Make.text([.refused(reason: "the window closed", final: false)]))
        #expect(await eventually { sessions.feeds.allSatisfy { $0.idle } })
        #expect(sessions.listFailed)

        mac.list(open)
        sessions.reload()
        #expect(await eventually { !sessions.listFailed && sessions.feeds.allSatisfy { !$0.idle } })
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
        #expect(sessions.feeds.isEmpty)
        #expect(sessions.summary == HostSessions.Summary(windows: nil, worst: nil, partial: false))
        link.suspend()
    }

    @Test(arguments: [(Self.serverVersion, Host.Kind?.some(.server)), (#"{"ok":true,"result":{}}"#, nil)])
    func aHostOfUnknownKindIsAskedAndOneThatCannotServeSaysSo(version: String, kind: Host.Kind?) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], reply: Mac(version: version).reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: nil)

        link.start()

        if let kind {
            #expect(await eventually { sessions.feeds.count == 1 })
            #expect(store.hosts.first?.kind == kind)
        } else {
            #expect(await eventually { sessions.availability == .cannotServe("studio cannot serve its sessions; update agterm there or run agterm-server") })
            #expect(sessions.feeds.isEmpty)
        }
        link.suspend()
    }

    @Test func aSplitSessionWithOneHeldPaneOpensItsRunningPane() async throws {
        let mac = Mac(version: Self.serverVersion)
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)
        link.start()
        #expect(await eventually { sessions.feeds.count == 1 && server.streamsOpened == 1 })
        let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        var session = Make.session("split")
        session.panes = [CatalogPane(identity: UUID(), daemon: "agterm-a", endpoint: endpoint, held: true),
                         CatalogPane(identity: UUID(), daemon: "agterm-b", endpoint: endpoint)]
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [session])]))]))
        #expect(await eventually { sessions.feeds[0].snapshot != nil })

        let pane = sessions.openPane(session.id)

        #expect(pane?.pane.identity == session.panes[1].identity)
        link.suspend()
    }

    @Test func foldingBelongsToItsWindowAndAFreshSnapshotDropsWorkspacesItNoLongerHas() async throws {
        let mac = Mac(version: Self.macVersion)
        let open = Self.windows(6)
        mac.list(open)
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .mac)
        link.start()
        #expect(await eventually { sessions.feeds.count == 5 && server.streamsOpened == 5 })
        let (kept, dropped) = (UUID(), UUID())
        sessions.toggleFold(kept)
        sessions.toggleFold(dropped)

        sessions.select(open[5].id)
        #expect(sessions.folded.isEmpty)
        sessions.select(open[0].id)
        #expect(sessions.folded == [kept, dropped])
        #expect(await eventually { server.streamsOpened == 6 })

        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", id: kept, [])]))]))
        #expect(await eventually { sessions.folded == [kept] })
        link.suspend()
    }

    @Test func pauseEndsEveryStreamAndKeepsTheLastCatalog() async throws {
        let mac = Mac(version: Self.serverVersion)
        let server = try TestSSHServer(accept: [keys.publicKey], reply: mac.reply)
        defer { server.stop() }
        let (sessions, link) = try served(server, kind: .server)
        link.start()
        #expect(await eventually { server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [])]))]))
        #expect(await eventually { sessions.feed?.fresh == true })

        sessions.pause()

        #expect(await eventually { server.seen.channelCloses == 1 })
        #expect(sessions.feed?.fresh == false)
        #expect(sessions.feed?.snapshot != nil)
        link.suspend()
    }
}
