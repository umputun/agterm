import ArgumentParser
import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore
@testable import agtermctlKit

@MainActor
final class CommandJourneyTests {
    private let harness: ServerHarness
    private let socketPath: String
    private let socket: ServerControlSocket
    private var printed = ""

    init() throws {
        let harness = try ServerHarness(history: true)
        self.harness = harness
        socketPath = harness.scratch.root + "/s.sock"
        socket = ServerControlSocket(path: socketPath, handler: { await harness.actions.serve($0) })
        try socket.start()
    }

    deinit { socket.stop() }

    private func send(_ argv: [String]) async throws -> ControlResponse {
        let request: ControlRequest = switch try Agtermctl.parseAsRoot(argv) {
        case let send as Msg.Send: try send.makeRequest(body: send.text ?? "", env: [:])
        case let read as Msg.Read: try read.makeRequest(env: [:])
        case let ask as Ask.Open: try ask.makeRequest()
        case let command as any RequestCommand: try command.makeRequest()
        case let other: throw ValidationError("\(type(of: other)) sends no request")
        }
        let client = SocketClient(path: socketPath, callTimeout: 300)
        let reply = try await offPool { try client.send(request) }.response
        printed = SocketClient.formatResponse(reply)
        return reply
    }

    @discardableResult
    private func run(_ argv: String..., location: SourceLocation = #_sourceLocation) async throws -> ControlResult {
        let reply = try await send(argv)
        try #require(reply.ok, "\(argv): \(reply.error ?? "")", sourceLocation: location)
        return reply.result ?? ControlResult()
    }

    private func newSession(_ name: String, _ more: String...) async throws -> String {
        let reply = try await send(["session", "new", "--name", name, "--cwd", harness.scratch.root] + more)
        return try #require(reply.result?.id, "\(reply)")
    }

    private func workspaces() async throws -> [ControlWorkspaceNode] {
        try #require(try await run("tree").tree).workspaces
    }

    private func node(_ id: String) async throws -> ControlSessionNode? {
        try await workspaces().flatMap(\.sessions).first { $0.id == id }
    }

    private func daemon(_ session: String, split: Bool = false) throws -> String {
        let session = try #require(UUID(uuidString: session).flatMap { harness.store.session(withID: $0) })
        return ZmxSupport.daemonName(for: split ? try #require(session.splitPaneIdentity) : session.paneIdentity)
    }

    @Test func aSessionIsCreatedRenamedTypedIntoClosedAndReopened() async throws {
        let kept = try await newSession("kept")
        let id = try await newSession("first", "--command", "htop")
        try await run("session", "rename", "second", "--target", id)
        try await run("session", "type", "ls", "--target", id)
        let pane = try daemon(id)
        #expect(harness.runner.typed.map(\.name) == [pane])
        #expect(try await node(id)?.name == "second")

        #expect(printed.contains("second"))
        let undo = try #require(try await run("session", "close", "--undoable", "--target", id).undoID)
        #expect(try await node(id) == nil)
        #expect(printed.contains("kept") && !printed.contains("second"))
        try await run("session", "undo", "--target", undo)
        #expect(try await node(id)?.name == "second")
        #expect(harness.runner.kills.isEmpty)

        try await run("session", "close", "--target", id)
        #expect(harness.runner.kills == [pane])
        let entry = try #require(try await run("recent", "list").recent?.first?.id)
        #expect(printed.contains("second"))
        try await run("recent", "open", entry)
        #expect(try await workspaces().flatMap(\.sessions).map(\.name).sorted() == ["kept", "second"])

        let stale = try await send(["session", "close", "--target", kept, "--target", UUID().uuidString])
        #expect(!stale.ok)
        #expect(try await node(kept) != nil)
        #expect(harness.runner.kills == [pane])
        let more = try await newSession("more")
        let both = Set([try daemon(kept), try daemon(more)])
        try await run("session", "close", "--target", kept, "--target", more)
        #expect(Set(harness.runner.kills.dropFirst()) == both)
    }

    @Test func aSplitTakesInputSwapsAndClosesOnItsOwnPane() async throws {
        let id = try await newSession("a")
        try await run("session", "split", "on", "--target", id)
        let (left, right) = (try daemon(id), try daemon(id, split: true))
        try await run("zmx", "list")
        #expect(printed.contains(left) && printed.contains(right))
        try await run("session", "type", "one", "--pane", "right", "--target", id)
        try await run("session", "swap", "--target", id)
        try await run("session", "type", "two", "--pane", "right", "--target", id)
        let token = try #require(UUID(uuidString: id).flatMap { harness.store.session(withID: $0) }).paneIdentity.uuidString
        let pinned = try await run("session", "type", "three", "--pane", "right", "--pane-id", token, "--target", id)
        #expect(pinned.pane == "left")
        let split = try #require(UUID(uuidString: id).flatMap { harness.store.session(withID: $0) }?.splitPaneIdentity).uuidString
        #expect(try await run("session", "type", "four", "--pane-id", split, "--target", id).pane == "right")
        #expect(harness.runner.typed.map(\.name) == [right, left, right, left])

        try await run("session", "split", "close", "--target", id)
        #expect(harness.runner.kills == [left])
        #expect(try await node(id)?.hasSplit != true)
        try await run("session", "type", "five", "--target", id)
        #expect(harness.runner.typed.last?.name == right)
    }

    @Test func workspacesHoldMoveAndDeleteTheirSessions() async throws {
        let work = try #require(try await run("workspace", "new", "work").id)
        let other = try #require(try await run("workspace", "new", "other").id)
        let a = try await newSession("a", "--workspace", work)
        let b = try await newSession("b", "--workspace", work)
        let c = try await newSession("c", "--workspace", other)
        let pane = try daemon(c)
        try await run("session", "move", other, "--target", a)
        try await run("session", "move", "--before", c, "--target", a)
        try await run("workspace", "move", "--to", "up", "--target", other)
        try await run("workspace", "rename", "renamed", "--target", work)
        let made = try await newSession("d", "--workspace-name", "fresh", "--create-workspace")
        let beside = try await newSession("e", "--workspace-name", "fresh")
        #expect(try await workspaces().filter { $0.name == "fresh" }.map { $0.sessions.map(\.id) } == [[made, beside]])
        let named = try await workspaces().filter { [work, other].contains($0.id) }
        #expect(named.map(\.name) == ["other", "renamed"])
        #expect(named.map { $0.sessions.map(\.id) } == [[a, c], [b]])
        let placed = [try await run("workspace", "new", "first", "--before", other).id, try await run("workspace", "new", "next", "--after", other).id]
        #expect(try await workspaces().filter { placed.contains($0.id) || [work, other].contains($0.id) }.map(\.name)
            == ["first", "other", "next", "renamed"])

        try await run("session", "move", work, "--target", a)
        try await run("workspace", "delete", "--target", other)
        #expect(harness.runner.kills == [pane])
        #expect(try await workspaces().filter { $0.id == work }.map { $0.sessions.map(\.id) } == [[b, a]])
    }

    @Test func companionsFollowTheirParent() async throws {
        let parent = try await newSession("parent"), other = try await newSession("other")
        let one = try await newSession("one", "--parent", parent), two = try await newSession("two", "--parent", parent)
        try await run("session", "move", "--to", "up", "--target", two)
        #expect(try await workspaces().flatMap(\.sessions).filter { $0.parent == parent }.map(\.id) == [two, one])
        try await run("session", "move", "--parent", other, "--target", one)
        try await run("session", "move", "--top-level", "--target", two)
        #expect(try await node(one)?.parent == other)
        #expect(try await node(two)?.parent == nil)

        try await run("session", "split", "on", "--target", other)
        let panes = Set([try daemon(other), try daemon(other, split: true), try daemon(one)])
        let closed = try await run("session", "close", "--target", other).closed
        #expect(closed.map(Set.init) == [other, one])
        #expect(Set(harness.runner.kills) == panes)
        #expect(try await node(two) != nil)

        let window = try #require(try await run("window", "list").windows?.first?.id)
        let three = try await newSession("three", "--parent", two)
        let checked = ["session", "close", "--target", two, "--window", window, "--expect-companions"]
        let stale = try await send(checked + [""])
        #expect(stale.error == "session companions changed; read tree before retrying")
        #expect(try await node(three) != nil)
        let ended = Set([try daemon(two), try daemon(three)])
        let group = try await send(checked + [three])
        #expect(group.ok, "\(group.error ?? "")")
        #expect(group.result?.closed.map(Set.init) == [two, three])
        #expect(ended.isSubset(of: harness.runner.kills))
    }

    @Test func whatIsSetOnASessionIsInTheTree() async throws {
        let id = try await newSession("a")
        let start = try #require(await harness.actions.serve(ControlRequest(cmd: .eventsRead)).result?.events)
        try await run("session", "status", "blocked", "--target", id)
        try await run("session", "context", "the topic", "--target", id)
        try await run("session", "info", "a line", "--target", id)
        try await run("session", "progress", "set", "40", "--target", id)
        try await run("session", "flag", "on", "--target", id)
        try await run("session", "tint", "#ff0000", "--target", id)
        try await run("notify", "look", "--target", id)
        let set = try #require(try await node(id))
        #expect([set.status, set.context, set.info, set.tint] == ["blocked", "the topic", "a line", "#ff0000"])
        #expect(set.progress?.map(\.percent) == [40])
        #expect(set.flagged)
        #expect(set.unseen == 1)

        try await run("session", "status", "idle", "--target", id)
        try await run("session", "context", "--clear", "--target", id)
        try await run("session", "info", "--clear", "--target", id)
        try await run("session", "progress", "clear", "--target", id)
        try await run("session", "flag", "off", "--target", id)
        try await run("session", "tint", "clear", "--target", id)
        try await run("session", "seen", "--target", id)
        let cleared = try #require(try await node(id))
        #expect([cleared.status, cleared.context, cleared.info, cleared.tint] == [nil, nil, nil, nil])
        #expect(cleared.progress == nil)
        #expect(!cleared.flagged)
        #expect((cleared.unseen ?? 0) == 0)

        try await run("session", "split", "on", "--target", id)
        try await run("session", "close", "--target", try await newSession("child", "--parent", id))
        var since = ControlArgs()
        (since.run, since.after) = (start.run.uuidString, String(start.next))
        let events = await harness.actions.serve(ControlRequest(cmd: .eventsRead, args: since)).result?.events?.items ?? []
        let lines = events.map { EventFormatter.human($0) }.joined(separator: "\n")
        for word in ["blocked", "previous=blocked", "look", "40%", "pane.split", "session.created child parent=\(id)", "session.closed child"] {
            #expect(lines.contains(word), "\(word) in \(lines)")
        }
    }

    @Test func aPanelAndAPageComeAndGo() async throws {
        let id = try await newSession("a")
        try await run("session", "hud", "open", "working", "--target", id)
        try await run("session", "hud", "update", "still working", "--target", id)
        #expect(try await node(id)?.hud?.message == "still working")
        try await run("session", "overlay", "resize", "--size-percent", "40", "--target", id)
        #expect(try await node(id)?.hud?.sizePercent == 40)
        try await run("session", "hud", "close", "--target", id)
        #expect(try await node(id)?.hud == nil)

        let file = harness.scratch.root + "/page.html"
        try "<p>hi</p>".write(toFile: file, atomically: true, encoding: .utf8)
        let page = try #require(try await run("session", "overlay", "open", "--html", file, "--target", id).pageID)
        #expect(try await node(id)?.htmlOverlays?.map(\.id) == [page])
        try await run("session", "overlay", "close", "--target", id)
        #expect(try await node(id)?.htmlOverlays == nil)
        #expect(try await run("session", "overlay", "result", "--page", page, "--target", id).pageOutcome?.outcome == .dismissed)

        let opened = try await run("session", "overlay", "open", "--html", file, "--js", "--accept-files", "--companion", "--target", id)
        let row = try #require(opened.id)
        #expect(try await node(row)?.parent == id)
        #expect(try await !send(["session", "overlay", "page-attach", "--target", row]).ok)
        #expect(try await run("session", "overlay", "page-attach", "--accept-files", "--target", row).companionPage?.acceptFiles == true)
    }

    @Test func pageKeyboardFlagsTravelIndependently() async throws {
        let id = try await newSession("keys")
        for flags in [["--ctrl-tab"], ["--page-keys-first"], ["--ctrl-tab", "--page-keys-first"]] {
            let args = ["session", "overlay", "open", "--url", "https://example.com/", "--js", "--target", id]
            #expect(try await send(args + flags).ok)
            let page = try #require(try await node(id)?.htmlOverlays?.first)
            #expect(page.ctrlTab == (flags.contains("--ctrl-tab") ? true : nil))
            #expect(page.pageKeysFirst == (flags.contains("--page-keys-first") ? true : nil))
            try await run("session", "overlay", "close", "--target", id)
        }
    }

    @Test func aDialogWaitsAndIsCancelled() async throws {
        let id = try await newSession("a")
        let ask = try #require(try await run("ask", "Proceed?", "--button", "yes=Yes", "--button", "no=No", "--no-block", "--target", id).id)
        #expect(try await run("ask", "result", ask).ask?.result == .pending)
        #expect(try await node(id)?.ask?.id == ask)
        try await run("ask", "cancel", ask)
        #expect(try await run("ask", "result", ask).ask?.result == .cancelled)
        #expect(try await node(id)?.ask == nil)

        let form = try #require(try await run("ask", "Which?", "--button", "ok=OK", "--hotkey", "ok=o", "--choice", "a=A", "--choice", "b=B",
                                              "--multiple", "--checked", "a", "--other", "Else", "--no-block", "--target", id).id)
        #expect(try await node(id)?.ask?.id == form)
        try await run("ask", "cancel", form)
        #expect(try await !send(["ask", "Which?", "--button", "a=A", "--button", "b=B", "--hotkey", "a=x", "--hotkey", "b=x", "--no-block", "--target", id]).ok)
        #expect(try await node(id)?.ask == nil)
    }

    @Test func aMessageReachesOnlyThePaneItNames() async throws {
        let id = try await newSession("a")
        try await run("session", "split", "on", "--target", id)
        let session = try #require(UUID(uuidString: id).flatMap { harness.store.session(withID: $0) })
        let (left, right) = ("\(id):\(session.paneIdentity)", "\(id):\(try #require(session.splitPaneIdentity))")
        try await run("msg", "send", "hello", "--to", "\(id):right", "--as", left)
        #expect(try await run("msg", "read", "--as", left).messages == [])
        #expect(try await run("msg", "read", "--ack", "--as", right).messages?.map(\.body) == ["hello"])
        #expect(try await run("msg", "read", "--as", right).messages == [])
    }

    private final class RemoteEffects: RemoteCatalogEffects {
        func attachCommand(host _: String, pane: CatalogPane, claim _: Bool) -> String { "attach \(pane.daemon)" }
        func catalogRowAdded(_: agtermCore.Session) {}
        func catalogRowRemoved(_: UUID) {}
        func catalogRowEnded(_: UUID) {}
        func catalogPaneNeedsAttach(_: UUID, session _: UUID) {}
        func catalogBound(_: UUID) -> Bool { true }
        func catalogStateChanged(_: RemoteCatalogMirror.State) {}
    }

    private final class MirrorSink: CatalogSink {
        let mirror: RemoteCatalogMirror
        init(_ mirror: RemoteCatalogMirror) { self.mirror = mirror }
        func offer(_ frame: CatalogFrame) -> Bool {
            guard let line = try? CatalogCodec.encode(frame), let read = try? CatalogCodec.decode(line.dropLast()) else { return false }
            _ = mirror.receive(read)
            return true
        }
        func close(_: CatalogHub.CloseReason) {}
    }

    private func serve(ssh argv: [String]) async -> (status: Int32, stdout: String) {
        do {
            // the state directory keeps a real agtermctl off the user's own app if the stub is ever missed
            let output = try ServerProcess.run(["/bin/sh", "-c", #require(argv.last)],
                                               environment: ["PATH": harness.scratch.bin + ":/usr/bin:/bin", "HOME": harness.scratch.root,
                                                             "AGTERM_STATE_DIR": harness.scratch.root], timeout: 10)
            #expect(output.status == 0, "\(output.stderr)")
            let words = output.stdout.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
            let reply = try await send(words)
            return (reply.ok ? 0 : 1, String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
        } catch {
            Issue.record(error)
            return (64, "")
        }
    }

    private static func outline(_ store: AppStore) -> [String] {
        store.workspaces.flatMap { workspace in
            [workspace.name] + workspace.sessions.map { "  \($0.id) \($0.displayName) \($0.parentID?.uuidString ?? "") \($0.hasSplit)" }
        }
    }

    @Test func aMacWindowWorksOnTheServersSessions() async throws {
        try writeExecutable(harness.scratch.bin + "/agtermctl", "#!/bin/sh\nprintf '%s\\0' \"$@\"\n")
        let mac = AppStore(persistence: PersistenceStore(directory: URL(fileURLWithPath: harness.scratch.root + "/mac")), paneFinalizer: nil)
        let effects = RemoteEffects()
        let mirror = RemoteCatalogMirror(host: "box", store: mac, effects: effects, viewState: RemoteWindowViewState())
        let actions = RemoteCatalogActions(mirror: mirror, runner: { argv in await self.serve(ssh: argv) })
        let sink = MirrorSink(mirror)
        try harness.actions.streams.catalogHub.subscribe(hello: CatalogHello(version: 1), sink: sink,
                                                         versions: harness.actions.catalogVersions)
        func run(_ argv: String..., location: SourceLocation = #_sourceLocation) async throws -> ControlResult {
            let command = try #require(try Agtermctl.parseAsRoot(argv) as? any RequestCommand)
            guard case .operation(let operation, let select) = RemoteOperation.parse(try command.makeRequest(), in: mac),
                  case .ready(let prepared) = actions.prepare(operation) else {
                Issue.record("\(argv) was refused", sourceLocation: location)
                return ControlResult()
            }
            let reply = await actions.send(prepared, selectingCreated: select)
            #expect(reply.ok, "\(argv): \(reply.error ?? "")", sourceLocation: location)
            #expect(Self.outline(mac) == Self.outline(harness.store), sourceLocation: location)
            return reply.result ?? ControlResult()
        }

        let work = try #require(try await run("workspace", "new", "my 'work' $HOME").id)
        #expect(harness.store.workspaces.contains { $0.name == "my 'work' $HOME" })
        let first = try #require(try await run("session", "new", "--name", "a", "--workspace", work).id)
        let second = try #require(try await run("session", "new", "--name=-b", "--after", first, "--no-select").id)
        #expect(mac.selectedSessionID?.uuidString == first)
        _ = try await run("session", "rename", "--target", first, "--", "-it's a \"name\"")
        _ = try await run("session", "split", "on", "--target", first)
        _ = try await run("session", "move", "--to", "top", "--target", second)
        let companion = try #require(try await run("session", "new", "--name", "c", "--parent", first).id)
        #expect(mac.selectedSessionID?.uuidString == companion)
        _ = try await run("session", "move", "--parent", second, "--target", companion)
        _ = try await run("session", "move", "--top-level", "--target", companion)
        _ = try await run("session", "swap", "--target", first)
        _ = try await run("session", "scratch", "on", "--target", first)
        _ = try await run("session", "scratch", "off", "--target", first)
        let copy = try #require(try await run("session", "duplicate", "--target", first).id)
        _ = try await run("session", "close", "--target", copy)
        _ = try await run("session", "split", "close", "--target", first)
        _ = try await run("session", "close", "--undoable", "--target", second)
        #expect(try await node(second) == nil)
        guard case .ready(let undo) = actions.prepare(.undoClose(try #require(actions.takeUndo()))) else { throw ValidationError("no undo") }
        #expect(await actions.send(undo).ok)
        #expect(mac.session(withID: try #require(UUID(uuidString: second))) != nil)
        _ = try await run("session", "close", "--target", second)
        #expect(await actions.listRecent().result?.recent?.first?.title == "-b")
        _ = try await run("workspace", "flag", "on", "--target", work)
        _ = try await run("workspace", "flag", "off", "--target", work)
        _ = try await run("workspace", "tint", "#00ff00", "--target", work)
        let later = try #require(try await run("workspace", "new", "later").id)
        #expect(mac.currentWorkspaceID?.uuidString == later)
        _ = try await run("workspace", "rename", "sooner", "--target", later)
        _ = try await run("workspace", "move", "--to", "up", "--target", later)
        _ = try await run("session", "move", later, "--target", first)
        _ = try await run("session", "flag", "on", "--target", first)
        _ = try await run("session", "tint", "#ff0000", "--target", first)
        #expect(try await node(first)?.flagged == true)
        #expect(mac.workspaces.flatMap(\.sessions).filter(\.flagged).map(\.id.uuidString) == [first])
        _ = try await run("session", "move", work, "--target", first)
        _ = try await run("workspace", "delete", "--target", later)
        try await self.run("session", "rename", "renamed on the server", "--target", companion)
        #expect(Self.outline(mac) == Self.outline(harness.store))
        #expect(mac.workspaces.flatMap(\.sessions).map(\.displayName) == ["renamed on the server", "-it's a \"name\""])

        let firstID = try #require(UUID(uuidString: first))
        let shown = try #require(mac.session(withID: firstID))
        let sides = [shown, try #require(harness.store.session(withID: firstID))]
        _ = try await run("session", "rename", "--target", first, "--", "")
        for side in sides { side.oscTitle = "vim" }
        #expect(shown.displayName == "vim")
        _ = try await run("session", "rename", "vim", "--target", first)
        for side in sides { side.oscTitle = "top" }
        #expect(shown.displayName == "vim")
        _ = try await run("session", "rename", "--target", first, "--", "")
        #expect(shown.displayName == "top")
        _ = try await run("workspace", "delete", "--target", work)
    }
}
