import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Runs the real `agtermctl` against the app's control server on a private socket.
@MainActor
final class MacCommandJourneyTests: XCTestCase {
    private var stateDir: URL!
    private var socketPath: String!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-journey-\(UUID().uuidString)")
        // a path under stateDir can exceed the socket path limit
        socketPath = "/tmp/agterm-test-\(UUID().uuidString.prefix(8)).sock"
        library = WindowLibrary(directory: stateDir)
        actions = AppActions(library: library)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        server = ControlServer(library: library, actions: actions, settingsModel: settings,
                               identity: AppIdentity(version: "9.9.9", commit: "testsha"), socketPath: socketPath)
        server.start()
        XCTAssertEqual(server.boundSocketPath, socketPath)
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        actions = nil
        library = nil
        unlink(socketPath + ".lock")
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func agtermctl(_ argv: [String], input: String = "") async throws -> (status: Int32, output: String) {
        // the state directory keeps a command that lost its --socket off the user's own app
        let environment = ["-i", "AGTERM_STATE_DIR=\(stateDir.path)", "HOME=\(stateDir.path)", "PATH=/usr/bin:/bin"]
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/agtermctl").path
        let stdin = try URL(fileURLWithPath: write(input, to: "stdin"))
        let result = await RemoteCommandProcessRunner().run(environment + [tool] + argv + ["--socket", socketPath], deadline: 20, input: stdin)
        return (result.status, result.stdout + result.stderr)
    }

    @discardableResult
    private func run(_ argv: String..., input: String = "", line: UInt = #line) async throws -> ControlResult {
        try await run(argv, input: input, line: line)
    }

    private func run(_ argv: [String], input: String = "", line: UInt = #line) async throws -> ControlResult {
        let (status, output) = try await agtermctl(argv + ["--json"], input: input)
        XCTAssertEqual(status, 0, "\(argv): \(output)", line: line)
        let reply = try JSONDecoder().decode(ControlResponse.self, from: Data(output.utf8))
        XCTAssertTrue(reply.ok, "\(argv): \(output)", line: line)
        return reply.result ?? ControlResult()
    }

    private func tree(window: String? = nil) async throws -> ControlTree {
        let result = try await run(["tree"] + (window.map { ["--window", $0] } ?? []))
        return try XCTUnwrap(result.tree)
    }

    private func node(_ id: String, window: String? = nil) async throws -> ControlSessionNode? {
        try await tree(window: window).workspaces.flatMap(\.sessions).first { $0.id == id }
    }

    private func write(_ text: String, to name: String) throws -> String {
        let file = stateDir.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    func testFullscreenActionRequiresAKeyWindow() async throws {
        try XCTSkipUnless(NSApp.keyWindow == nil, "test host has a key window")
        let rejected = try await agtermctl(["act", "toggle_fullscreen"])
        XCTAssertEqual(rejected.status, 1, rejected.output)
        XCTAssertTrue(rejected.output.contains("no key window"), rejected.output)
    }

    func testTreeRespondsWhileRenameActionIsModal() async throws {
        XCTAssertNil(NSApp.modalWindow)
        // a modal-mode timer can dismiss the alert even if the main queue stalls
        let watchdog = Timer(timeInterval: 8, repeats: false) { _ in
            MainActor.assumeIsolated {
                XCTFail("Rename Window stalled the control socket")
                NSApp.abortModal()
            }
        }
        RunLoop.main.add(watchdog, forMode: .modalPanel)
        defer { watchdog.invalidate() }

        try await run("act", "rename_window")
        let deadline = ContinuousClock.now + .seconds(5)
        while NSApp.modalWindow == nil && watchdog.isValid && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let alert = try XCTUnwrap(NSApp.modalWindow)
        defer { if NSApp.modalWindow === alert { NSApp.abortModal() } }
        let rejected = try await agtermctl(["act", "close_session"])
        XCTAssertEqual(rejected.status, 1, rejected.output)
        XCTAssertTrue(rejected.output.contains("modal dialog is open"), rejected.output)
        _ = try await tree()
        XCTAssertTrue(NSApp.modalWindow === alert)
    }

    func testACommandReachesTheWindowItNames() async throws {
        let back = try XCTUnwrap(library.activeWindowID).uuidString
        let behind = try XCTUnwrap(library.activeStore?.activeSession?.id.uuidString)
        library.newWindow(name: "front")
        let front = try XCTUnwrap(library.activeStore?.activeSession?.id.uuidString)

        let created = try await run("session", "new", "--name", "there", "--window", back).id
        let there = try await node(XCTUnwrap(created), window: back)
        XCTAssertEqual(there?.name, "there")
        try await run("session", "flag", "on", "--target", behind)
        let (flagged, untouched) = (try await node(behind, window: back), try await node(front))
        XCTAssertEqual(flagged?.flagged, true)
        XCTAssertEqual(untouched?.flagged, false)

        let missing = try await agtermctl(["session", "close", "--target", UUID().uuidString])
        XCTAssertEqual(missing.status, 1)
        let misused = try await agtermctl(["session", "flag", "--nonsense"])
        XCTAssertEqual(misused.status, 64)
        try await run("session", "close", "--target", behind)
        let (closed, kept) = (try await node(behind, window: back), try await node(front))
        XCTAssertNil(closed)
        XCTAssertNotNil(kept)
    }

    func testSessionsAndWorkspacesMoveAndComeBack() async throws {
        let workspace = try await run("workspace", "new", "work").id
        let work = try XCTUnwrap(workspace)
        var ids: [String] = []
        for name in ["a", "b"] {
            let created = try await run("session", "new", "--name", name, "--workspace", work).id
            ids.append(try XCTUnwrap(created))
        }
        let (a, b) = (ids[0], ids[1])
        try await run("session", "move", "--before", a, "--target", b)
        try await run("session", "move", "--parent", b, "--target", a)
        let nested = try await node(a)
        XCTAssertEqual(nested?.parent, b)
        try await run("session", "move", "--top-level", "--target", a)
        try await run("session", "split", "on", "--target", a)
        try await run("session", "resize", "--split-ratio", "0.3", "--target", a)
        try await run("session", "go", "--to", "first")
        try await run("workspace", "rename", "renamed", "--target", work)
        let store = try XCTUnwrap(library.activeStore)
        let moved = try XCTUnwrap(store.workspaces.first { $0.id.uuidString == work })
        XCTAssertEqual(moved.name, "renamed")
        XCTAssertEqual(moved.sessions.map(\.displayName), ["b", "a"])
        XCTAssertEqual(moved.sessions[1].splitRatio, 0.3)

        let undo = try await run("session", "close", "--undoable", "--target", a).undoID
        try await run("session", "undo", "--target", XCTUnwrap(undo))
        let restored = try await node(a)
        XCTAssertEqual(restored?.hasSplit, true)
        try await run("session", "close", "--target", a)
        let recent = try await run("recent", "list").recent?.first?.id
        try await run("recent", "open", XCTUnwrap(recent))
        let reopened = try await node(a)
        XCTAssertEqual(reopened?.name, "a")
        try await run("workspace", "delete", "--target", work)
        XCTAssertFalse(store.workspaces.contains { $0.id == moved.id })
    }

    func testWhatIsSetOnAWindowIsInItsTree() async throws {
        let work = try await run("workspace", "new", "work").id
        let id = try await run("session", "new", "--name", "a", "--workspace", XCTUnwrap(work)).id
        let before = try await tree()
        XCTAssertFalse(before.workspaceFilter ?? false)
        try await run("session", "flag", "on", "--target", XCTUnwrap(id))
        try await run("sidebar", "mode", "flagged")
        try await run("sidebar", "flagged-layout", "tree")
        try await run("sidebar", "width", "300")
        try await run("workspace", "focus", "on", "--target", XCTUnwrap(work))
        try await run("workspace", "collapse", "--target", XCTUnwrap(work))
        try await run("workspace", "tint", "#00ff00", "--target", XCTUnwrap(work))
        try await run("session", "background", "color", "#112233", "--target", XCTUnwrap(id))
        try await run("session", "scratch", "on", "--target", XCTUnwrap(id))
        try await run("browser", "links", "overlay75")
        let set = try await tree()
        XCTAssertEqual([set.sidebarMode, set.sidebarFlaggedLayout, set.linkOpenMode], ["flagged", "tree", "overlay75"])
        XCTAssertEqual(set.sidebarWidth, 300)
        XCTAssertEqual(set.flaggedOrder, [id].compactMap { $0 })
        XCTAssertEqual(set.workspaceFilter, true)
        let shown = try XCTUnwrap(set.workspaces.first { $0.id == work })
        XCTAssertEqual(shown.tint, "#00ff00")
        XCTAssertNotNil(shown.sessions.first?.background)
        XCTAssertEqual(shown.sessions.first?.scratch, true)

        try await run("sidebar", "mode", "tree")
        try await run("sidebar", "hide")
        try await run("session", "background", "clear", "--target", XCTUnwrap(id))
        try await run("session", "scratch", "off", "--target", XCTUnwrap(id))
        let back = try await tree()
        XCTAssertEqual(back.sidebarMode, "tree")
        XCTAssertEqual(back.sidebarVisible, false)
        XCTAssertNil(back.workspaces.first { $0.id == work }?.sessions.first?.background)
    }

    func testPagesAndPanelsComeAndGo() async throws {
        let id = try XCTUnwrap(library.activeStore?.activeSession?.id.uuidString)
        let log = try write("one\ntwo\n", to: "a.log"), patch = try write("diff --git a/x b/x\n", to: "a.diff")
        let markdown = try write("# hi\n", to: "a.md"), html = try write("<p>hi</p>", to: "a.html")

        try await run("session", "overlay", "open", "--text", log, "--follow-file", "--target", id)
        try await run("session", "overlay", "wrap", "on", "--target", id)
        try await run("session", "overlay", "search", "two", "--target", id)
        try await run("session", "overlay", "follow", "off", "--target", id)
        let text = try await node(id)?.htmlOverlays?.first?.text
        XCTAssertEqual(text?.wrap, true)
        XCTAssertEqual(text?.following, false)
        XCTAssertEqual(text?.search?.query, "two")
        let wrong = try await agtermctl(["session", "overlay", "changes", "--next", "--target", id])
        XCTAssertEqual(wrong.status, 1)
        try await run("session", "overlay", "close", "--target", id)

        let records = try write(#"{"a":{"b":1}}"# + "\n", to: "a.jsonl")
        try await run("session", "overlay", "open", "--text", records, "--target", id)
        try await run("session", "overlay", "expand", "on", "--target", id)
        let expanded = try await node(id)
        XCTAssertEqual(expanded?.htmlOverlays?.first?.text?.expand, true)
        try await run("session", "overlay", "close", "--target", id)

        for (flag, file) in [("--text", patch), ("--markdown", markdown), ("--html", html)] {
            let page = try await run("session", "overlay", "open", flag, file, "--size-percent", "50", "--target", id).pageID
            let shown = try await node(id)
            XCTAssertEqual(shown?.overlaySizePercent, 50)
            try await run("session", "overlay", "resize", "--full", "--target", id)
            try await run("session", "overlay", "hide", "--target", id)
            let hidden = try await node(id)
            XCTAssertNil(hidden?.overlaySizePercent)
            XCTAssertEqual(hidden?.hiddenOverlays, ["session"])
            try await run("session", "overlay", "show", "--target", id)
            let back = try await node(id)
            XCTAssertNil(back?.hiddenOverlays)
            try await run("session", "overlay", "submit", "--value", "answer", "--target", id)
            let answer = try await agtermctl(["session", "overlay", "result", "--page", XCTUnwrap(page)])
            XCTAssertTrue(answer.output.contains(#""value":"answer""#), answer.output)
            let gone = try await node(id)
            XCTAssertNil(gone?.htmlOverlays)
        }

        try await run("session", "overlay", "open", "htop", "--pane", "left", "--target", id)
        let left = try await node(id)
        XCTAssertEqual(left?.paneOverlays, ["left"])
        try await run("session", "overlay", "close", "--pane", "left", "--target", id)
        try await run("session", "hud", "open", "working", "--spinner", "--target", id)
        try await run("session", "hud", "update", "done", "--target", id)
        let hud = try await node(id)
        XCTAssertEqual(hud?.hud?.message, "done")
        try await run("session", "hud", "close", "--target", id)
        let cleared = try await node(id)
        XCTAssertNil(cleared?.hud)
    }

    func testAPickerAndADialogWaitForAnAnswer() async throws {
        let window = try XCTUnwrap(library.activeWindowID)
        let id = try XCTUnwrap(library.activeStore?.activeSession?.id.uuidString)
        let picker = PickController()
        PickRegistry.shared.register(window, controller: picker)
        defer { PickRegistry.shared.unregister(window) }

        let pick = try await opened("pick", "open", "--no-block", input: "one\ntwo\n")
        let waiting = try await agtermctl(["pick", "result", pick])
        XCTAssertNotEqual(waiting.status, 0)
        XCTAssertEqual(picker.pending?.items.map(\.label), ["one", "two"])
        picker.resolve(ControlPickResult(result: .picked, id: "two", label: "two"))
        let picked = try await agtermctl(["pick", "result", pick])
        XCTAssertEqual(picked.status, 0)
        XCTAssertTrue(picked.output.contains("two"), picked.output)

        let ask = try await opened("ask", "open", "Sure?", "--button", "yes", "--no-block", "--target", id)
        let asked = try await node(id)
        XCTAssertEqual(asked?.ask?.id, ask)
        try await run("ask", "cancel", ask)
        let cancelled = try await node(id)
        XCTAssertNil(cancelled?.ask)
        let result = try await agtermctl(["ask", "result", ask])
        XCTAssertTrue(result.output.contains("cancelled"), result.output)
    }

    private func opened(_ argv: String..., input: String = "") async throws -> String {
        let reply = try await agtermctl(argv, input: input)
        return try XCTUnwrap(JSONDecoder().decode([String: String].self, from: Data(reply.output.utf8))["id"], reply.output)
    }
}
