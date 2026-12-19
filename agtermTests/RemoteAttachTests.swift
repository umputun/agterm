import XCTest
@testable import agterm
import agtermCore

@MainActor
final class RemoteAttachTests: XCTestCase {
    private var stateDir: URL!
    private var configDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var attacher: FakeAttacher!
    private var controller: PickController!
    private var windowID: WindowInfo.ID!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-attach-\(UUID().uuidString)", isDirectory: true)
        configDir = stateDir.appendingPathComponent("cfg", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try SettingsStore(directory: stateDir).save(AppSettings(configDirectory: configDir.path))
        library = WindowLibrary(directory: stateDir)
        attacher = FakeAttacher()
        actions = AppActions(library: library)
        actions.settingsModel = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        actions.remoteAttacher = attacher
        windowID = try XCTUnwrap(library.activeWindowID)
        controller = PickController()
        PickRegistry.shared.register(windowID, controller: controller)
    }

    override func tearDown() async throws {
        PickRegistry.shared.unregister(windowID)
        actions = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private var remotesFile: URL { configDir.appendingPathComponent("remotes.conf") }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<2000 where !condition() { await Task.yield() }
        XCTAssertTrue(condition(), what)
    }

    private func listing(_ sessions: [ControlRemoteSession]) -> ControlResponse {
        let endpoint = ControlZmxEndpoint(executable: "/zmx", socketDirectory: "/tmp/zmx")
        return ControlResponse(ok: true, result: ControlResult(
            remote: ControlRemoteTree(host: "studio", endpoint: endpoint, sessions: sessions)))
    }

    private let build = ControlRemoteSession(
        id: "s1", name: "build", windowID: "w1", windowName: "main", workspaceID: "ws1", workspaceName: "work",
        context: "release prep", cwd: "/repo", splitAxis: nil,
        panes: [ControlRemotePane(pane: "left", daemon: "d1", foreground: ["/usr/bin/vim", "a.txt"])],
        status: "blocked", statusColor: "#ff8800", statusShape: "star")

    private func waitForRemotes(_ expected: [String], _ what: String) async {
        let deadline = Date().addingTimeInterval(5)
        while actions.configuredRemotes.map(\.destination) != expected, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(actions.configuredRemotes.map(\.destination), expected, what)
    }

    func testEditRemotesKeepsASymlinkWhoseTargetIsMissing() throws {
        let target = remotesFile.deletingLastPathComponent().appendingPathComponent("dotfiles-remotes.conf")
        try FileManager.default.createSymbolicLink(at: remotesFile, withDestinationURL: target)
        let session = try XCTUnwrap(library.activeStore?.activeSession)

        actions.editRemotes()

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: remotesFile.path), target.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(session.overlayCommand, ConfigPaths.editorCommand(forPath: remotesFile.path))
    }

    private func writeRemotes(_ text: String, expecting destinations: [String]) async throws {
        try text.write(to: remotesFile, atomically: true, encoding: .utf8)
        await waitForRemotes(destinations, "the watcher picks the file up")
    }

    func testAWindowSwitchWhileChoosingTheMacKeepsTheAttachInTheStartingWindow() async throws {
        try await writeRemotes("studio\nmini\n", expecting: ["studio", "mini"])
        let session = try XCTUnwrap(library.activeStore?.selectedSessionID?.uuidString)
        let other = library.newWindow(name: "other").id
        _ = library.loadStore(for: other)
        library.frontmostWindowID = windowID

        actions.attachRemote()
        await waitUntil("the machine picker opens") { controller.pending != nil }
        library.frontmostWindowID = other
        controller.resolve(ControlPickResult(result: .picked, id: "studio", label: "studio", index: 0))
        await waitUntil("the listing starts") { attacher.treeHosts == ["studio"] }

        guard case let .opened(hudSession, hudWindow, _) = attacher.huds.first else { return XCTFail("expected a progress panel") }
        XCTAssertEqual(hudSession, session)
        XCTAssertEqual(hudWindow, windowID.uuidString)
        attacher.answerTree(listing([build]))
        await waitUntil("the session picker opens in the starting window") { controller.pending?.items.first?.id == "s1" }
        controller.resolve(ControlPickResult(result: .picked, id: "s1", label: "build", index: 0))
        await waitUntil("the attach is requested") { attacher.attaches.count == 1 }
        XCTAssertEqual(attacher.attaches.first?.window, windowID.uuidString)
    }

    func testNewRemoteSessionReservesTheWidestProgressMessageAndAutoSizesErrors() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.workspaces.first)
        let destination = RemoteSessionDestination(store: store, workspace: workspace)
        attacher.createResponse = ControlResponse(ok: false, error: "offline")
        actions.newRemoteSession(on: "studio", into: destination, in: windowID)
        await waitUntil("progress and failure") { attacher.huds.count == 4 }
        guard attacher.huds.count == 4,
              case let .opened(_, _, asking) = attacher.huds[0],
              case let .updated(_, _, creating) = attacher.huds[1],
              case let .updated(_, _, attaching) = attacher.huds[2],
              case let .updated(_, _, failure) = attacher.huds[3] else {
            return XCTFail("expected one open and three updates")
        }
        let progress = [asking, creating, attaching]
        let widths = progress.map {
            HudLayout.panelSize(for: HudSpec(message: $0.message, spinner: .bar), pane: attacher.metrics).widthPercent
        }
        XCTAssertGreaterThan(widths[1], widths[0])
        XCTAssertGreaterThan(widths[1], widths[2])
        for spec in progress {
            XCTAssertEqual(spec.sizePercent, widths.max())
            XCTAssertTrue(spec.alignLeading)
        }
        XCTAssertFalse(failure.alignLeading)
        XCTAssertNil(failure.sizePercent)
    }

    func testProgressReusesThePanelThroughFailure() {
        let session = UUID().uuidString
        let window = windowID.uuidString
        let hud = RemoteAttachHud(attacher: attacher, session: session, window: window)
        hud.progress("asking")
        hud.progress("creating")
        hud.progress("attaching")
        hud.fail("offline")

        XCTAssertEqual(attacher.huds.count, 4)
        guard attacher.huds.count == 4,
              case .opened = attacher.huds[0],
              case let .updated(_, _, creating) = attacher.huds[1],
              case let .updated(_, _, attaching) = attacher.huds[2],
              case let .updated(_, _, failure) = attacher.huds[3] else {
            return XCTFail("expected one open and three updates")
        }
        XCTAssertTrue(creating.message.contains("creating"))
        XCTAssertTrue(attaching.message.contains("attaching"))
        XCTAssertEqual(attaching.spinner, .bar)
        XCTAssertEqual(attaching.hideAfter, AppActions.remoteAttachProgressSeconds)
        XCTAssertTrue(failure.message.contains("offline"))
        XCTAssertNil(failure.spinner)
        XCTAssertEqual(failure.hideAfter, AppActions.remoteAttachErrorSeconds)
        hud.close()
        XCTAssertEqual(attacher.huds.last, .closed(session: session, window: window))
    }

    func testProgressReopensAfterExpiryAndLeavesAnotherCallersPanelAlone() {
        let session = UUID().uuidString
        let window = windowID.uuidString
        let hud = RemoteAttachHud(attacher: attacher, session: session, window: window)
        hud.progress("asking")
        _ = attacher.closeHud(session, window: window)
        hud.progress("creating")
        guard case .opened = attacher.huds.last else { return XCTFail("expected a fresh panel") }
        attacher.postHud(HudSpec(message: "another caller"), session: session, generation: 100)
        let before = attacher.huds
        hud.progress("attaching")
        hud.close()
        XCTAssertEqual(attacher.huds, before)
    }

    private func window(_ id: String, _ name: String, open: Bool = true) -> ControlWindowNode {
        ControlWindowNode(id: id, name: name, open: open, active: false)
    }
}

@MainActor
private final class FakeAttacher: RemoteAttaching {
    struct Attach: Equatable {
        let host: String
        let session: String
        let window: String?
        var group = false
        var recordsHistory = true
    }

    enum Hud: Equatable {
        case opened(session: String?, window: String?, spec: HudSpec)
        case updated(session: String?, window: String?, spec: HudSpec)
        case closed(session: String?, window: String?)
    }

    private(set) var treeHosts: [String?] = []
    private(set) var originHosts: [String] = []
    var origin = RemoteOrigin.server
    private(set) var attaches: [Attach] = []
    private(set) var huds: [Hud] = []
    private var generations: [String: Int] = [:]
    private var opens = 0
    var attachResponse = ControlResponse(ok: true)
    private var trees: [CheckedContinuation<ControlResponse, Never>] = []

    func remoteOrigin(host: String) async -> RemoteOrigin {
        originHosts.append(host)
        return origin
    }

    func remoteTree(host: String?) async -> ControlResponse {
        treeHosts.append(host)
        return await withCheckedContinuation { trees.append($0) }
    }

    func attachRemoteSession(host: String, session: String, window: String?, recordsHistory: Bool) async -> ControlResponse {
        attaches.append(Attach(host: host, session: session, window: window, recordsHistory: recordsHistory))
        return attachResponse
    }

    func attachRemoteGroup(host: String, session: String, window: String?, recordsHistory: Bool) async -> ControlResponse {
        attaches.append(Attach(host: host, session: session, window: window, group: true, recordsHistory: recordsHistory))
        return attachResponse
    }

    func createRemoteCompanion(_: RemoteCompanionRequest, of _: UUID, in _: AppStore, selection _: AttachSelection,
                               progress _: (String) -> Void) async -> ControlResponse {
        ControlResponse(ok: false, error: "not scripted")
    }

    struct Create {
        let host: String
        let origin: RemoteSessionCreate.Origin
        let destination: RemoteSessionDestination
        let recordsHistory: Bool
    }

    var sessionOrigin = RemoteSessionOrigin.server
    private(set) var sessionOriginHosts: [String] = []
    private(set) var creates: [Create] = []
    var createResponse = ControlResponse(ok: true)

    func remoteSessionOrigin(host: String) async -> RemoteSessionOrigin {
        sessionOriginHosts.append(host)
        return sessionOrigin
    }

    func createRemoteSession(_ request: RemoteSessionCreate, origin: RemoteSessionCreate.Origin,
                             destination: RemoteSessionDestination, recordsHistory: Bool,
                             progress: (RemoteSessionProgress) -> Void) async -> ControlResponse {
        creates.append(Create(host: request.host, origin: origin, destination: destination, recordsHistory: recordsHistory))
        progress(.creating)
        progress(.attaching)
        return createResponse
    }

    let metrics = PaneMetrics(cellWidth: 10, cellHeight: 20, paneWidth: 1000, paneHeight: 600)
    func hudMetrics(for _: Session) -> PaneMetrics { metrics }

    func openHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        opens += 1
        postHud(spec, session: target, window: window, generation: opens)
        return ControlResponse(ok: true)
    }

    func updateHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        huds.append(.updated(session: target, window: window, spec: spec))
        return ControlResponse(ok: true)
    }

    func closeHud(_ target: String?, window: String?) -> ControlResponse {
        huds.append(.closed(session: target, window: window))
        generations[target ?? ""] = nil
        return ControlResponse(ok: true)
    }

    func hudGeneration(session: String) -> Int? { generations[session] }

    func postHud(_ spec: HudSpec, session: String?, window: String? = nil, generation: Int) {
        huds.append(.opened(session: session, window: window, spec: spec))
        generations[session ?? ""] = generation
    }

    func attachedRoute(_: ControlRequest) -> RemoteRoute? { nil }

    func runRemoteRoute(_: RemoteRoute, recordsHistory _: Bool) async -> ControlResponse { ControlResponse(ok: false) }
    func reopenAttached(_: UUID, window _: String?, recordsHistory _: Bool) async -> ControlResponse { ControlResponse(ok: false) }
    func undoOriginClose(_: AttachedUndo, window _: String, recordsHistory _: Bool) async -> ControlResponse {
        ControlResponse(ok: false)
    }

    func renameSession(_: UUID, to _: String, in _: AppStore) async -> String? { nil }
    func streamWaiting(_: UUID) -> Bool { false }
    func reconnectStream(_: UUID) -> Bool { false }
    func reconnectRemoteWindow(window _: String?) -> ControlResponse { ControlResponse(ok: false) }

    func answerTree(_ response: ControlResponse, call: Int = 0) {
        trees[call].resume(returning: response)
    }
}
