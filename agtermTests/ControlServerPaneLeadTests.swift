import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerPaneLeadTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var invocations: [ZmxClient.Invocation] = []
    private var zmxReply: (ZmxClient.Invocation) throws -> String = { _ in "" }
    private var panes: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-pane-lead-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
    }

    override func tearDown() async throws {
        panes.forEach(ZmxLeadBook.shared.forget)
        PaneLead.reattach = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func makeServer(zmx: Bool = true) -> ControlServer {
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { [unowned self] in
            invocations.append($0)
            return try zmxReply($0)
        }
        return ControlServer(library: library, actions: AppActions(library: library),
                             settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                             identity: AppIdentity(version: "test", commit: "test"), zmxClient: zmx ? client : nil,
                             socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    /// A pane in `role`, local (its own daemon) or attached from another Mac.
    private func pane(role: ZmxLeadRole?, local: Bool = true) throws -> (GhosttySurfaceView, UUID) {
        let identity = UUID()
        panes.append(identity)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                      env: ["AGTERM_PANE_ID": identity.uuidString], backedByZmx: local)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: identity)
        if let role {
            _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:\(role.rawValue):1")),
                                         pane: identity)
        }
        return (view, identity)
    }

    // pins a swap during the realize wait sending an id's keystrokes to the terminal that took its slot
    func testTypeByPaneIDReachesItsTerminalAfterASwapDuringTheRealizeWait() async throws {
        let server = makeServer()
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID),
                                                     cwd: NSHomeDirectory()))
        let (target, identity) = try pane(role: nil)
        let (other, _) = try pane(role: nil)
        session.createSplitTerminal()
        session.surface = target
        session.splitSurface = other
        session.hasSplit = true
        let registry = SpawnRegistry(pacer: SpawnPacer())
        let key = UUID()
        registry.pacer.arm(order: [UUID(), key], burst: [])
        registry.enqueue(target, key: key, provider: LaunchSeedProvider(shouldPace: true) { _ in
            LaunchSeed(command: nil, initialInput: nil, waitAfterCommand: false)
        })
        XCTAssertFalse(target.requestSpawnPermit())
        let grant = registry.pacer.onGrant
        registry.pacer.onGrant = { granted in
            grant?(granted)
            XCTAssertNil(store.swapPanes(session.id))
            _ = ZmxLeadNotice(title: "zmx-role;n:leader:1").map { ZmxLeadBook.shared.apply($0, pane: identity) }
        }

        let typed = await server.typeSession(session.id.uuidString, window: nil,
                                             options: ControlSessionTypeOptions(text: "x", select: false, pane: nil,
                                                                                paneID: identity.uuidString))

        XCTAssertTrue(typed.ok, typed.error ?? "")
        XCTAssertEqual(typed.result?.pane, "right")
        XCTAssertEqual(invocations.map(\.arguments), [["type", ZmxSupport.daemonName(for: identity)]])
    }

    func testTypingIntoACoveredPaneGoesThroughTheDaemonByteForByte() throws {
        let server = makeServer()
        let (view, identity) = try pane(role: .follower)
        let session = UUID()
        var cleared: [StatusKeystroke] = []
        view.onUserInputClearsStatus = { cleared.append($0) }

        XCTAssertEqual(server.coveredType("echo hi\r\n", into: view, session: session),
                       ControlResponse(ok: true, result: ControlResult(id: session.uuidString)))
        XCTAssertEqual(server.coveredType("\n", into: view, session: session)?.ok, true)

        XCTAssertEqual(invocations.map(\.arguments), Array(repeating: ["type", ZmxSupport.daemonName(for: identity)], count: 3))
        XCTAssertEqual(invocations.map(\.input), [Data("echo hi".utf8), Data([0x0D]), Data([0x0D])],
                       "the final Return after text is its own call; a bare Return stays one")
        XCTAssertEqual(cleared.count, 2, "the input a blocked agent waited for clears its status, as typing does")

        zmxReply = { _ in throw ZmxClient.CommandError.failed(1, "error: type rejected") }
        XCTAssertEqual(server.coveredType("lost", into: view, session: session),
                       ControlResponse(ok: false, error: "could not confirm that the pane's zmx daemon queued the input; do not retry automatically"),
                       "input the daemon did not queue must never answer ok")
    }

    func testAFinalReturnTheDaemonDidNotConfirmIsAnErrorAndIsNeverRetried() throws {
        let server = makeServer()
        let (view, _) = try pane(role: .leader)
        var cleared: [StatusKeystroke] = []
        view.onUserInputClearsStatus = { cleared.append($0) }
        view._markedText = "ni"
        view._markedRange = NSRange(location: 0, length: 2)
        zmxReply = { [unowned self] _ in
            if invocations.count == 2 { throw ZmxClient.CommandError.timedOut }
            return ""
        }

        XCTAssertEqual(server.coveredType("one\ntwo\n", into: view, session: UUID()),
                       ControlResponse(ok: false, error: "text typed, but its final Return could not be confirmed; do not retype the text"))
        XCTAssertEqual(invocations.map(\.input), [Data("nione\rtwo".utf8), Data([0x0D])])
        XCTAssertEqual(view.pendingComposition, "", "the composition went with the text the daemon took")
        XCTAssertTrue(cleared.isEmpty, "the call errored and the agent may still wait for its Return, so its status stays")
    }

    func testACoveredPaneAttachedFromAnotherMacRefusesInsteadOfAnsweringWrong() throws {
        let server = makeServer()
        let (view, _) = try pane(role: .follower, local: false)
        let refusal = ControlResponse(ok: false,
                                      error: "pane is in use on another device; take the lead to drive it from here")

        XCTAssertEqual(server.coveredText(view, all: false, lines: nil), refusal)
        XCTAssertEqual(server.coveredCursor(view, controlID: "x"), refusal)
        XCTAssertEqual(server.coveredType("ls\n", into: view, session: UUID()), refusal)
        XCTAssertTrue(invocations.isEmpty)
    }

    // pins scripted input to a scratch another Mac leads going to its own surface, where the daemon drops it
    func testTypingIntoACoveredScratchFollowsThePaneRules() async throws {
        let server = makeServer()
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID),
                                                     cwd: NSHomeDirectory()))
        let (local, identity) = try pane(role: .follower)
        session.scratchSurface = local

        let typed = await server.injectText("ls", into: session.id, store: store, select: false, pane: .scratch)

        XCTAssertEqual(typed, ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString)))
        XCTAssertEqual(invocations.map(\.arguments), [["type", ZmxSupport.daemonName(for: identity)]])

        session.scratchSurface = try pane(role: .follower, local: false).0
        let refused = await server.injectText("ls", into: session.id, store: store, select: false, pane: .scratch)

        XCTAssertEqual(refused, ControlResponse(ok: false,
                                                error: "pane is in use on another device; take the lead to drive it from here"))
        XCTAssertEqual(invocations.count, 1)
    }

    func testSessionLeadByIdentityTakesThatPaneWhereverItSitsAndNeverItsReplacement() throws {
        let server = makeServer()
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID),
                                                     cwd: NSHomeDirectory()))
        var taken: [GhosttySurfaceView] = []
        PaneLead.reattach = { view, _ in taken.append(view) }
        let (left, leftID) = try pane(role: .follower)
        let (right, rightID) = try pane(role: .follower)
        session.createSplitTerminal()
        session.surface = left
        session.splitSurface = right
        session.hasSplit = true

        XCTAssertNil(store.swapPanes(session.id))
        XCTAssertTrue(server.takeSessionLead(session.id.uuidString, window: nil, identity: leftID).ok)
        XCTAssertTrue(taken.last === left, "the swap moved the pane, and its identity follows it")

        session.surface = right
        session.splitSurface = nil
        session.hasSplit = false
        XCTAssertTrue(server.takeSessionLead(session.id.uuidString, window: nil, identity: rightID).ok)
        XCTAssertTrue(taken.last === right, "a promotion moved the pane into the primary slot")

        let (replacement, _) = try pane(role: .follower)
        session.splitSurface = replacement
        session.hasSplit = true
        XCTAssertEqual(server.takeSessionLead(session.id.uuidString, window: nil, identity: leftID),
                       ControlResponse(ok: false, error: "no pane \(leftID.uuidString) in this session"))
        XCTAssertEqual(taken.count, 2, "the pane that took the removed one's slot is never taken")
    }

    func testACoveredLiveScratchIsReattachedInItsOwnSlot() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID),
                                                     cwd: NSHomeDirectory()))
        let (old, identity) = try pane(role: .follower)
        store.recordLiveScratch(session.id, identity: identity)
        old.watermarkSession = session
        session.scratchSurface = old
        session.scratchActive = true
        let generation = session.scratchGeneration
        let services = agtermApp.SurfaceServices(library: library, actions: AppActions(library: library), zmxForegroundResolver: nil,
                                                 spawnRegistry: nil, launchContext: agtermApp.LaunchSpawnContext())

        XCTAssertTrue(agtermApp.reattachPane(old, claim: true, services: services))

        let fresh = try XCTUnwrap(session.scratchSurface as? GhosttySurfaceView)
        XCTAssertFalse(fresh === old)
        XCTAssertTrue(fresh.backedByZmx)
        XCTAssertEqual(fresh.paneToken, identity.uuidString)
        XCTAssertTrue(fresh.scratchOwner === session)
        XCTAssertEqual(session.scratchGeneration, generation + 1)
        XCTAssertTrue(session.scratchActive)
        XCTAssertEqual(session.scratchDaemon?.identity, identity)
        XCTAssertTrue(ZmxLeadBook.shared.reattaching(pane: identity))
        XCTAssertFalse(old.claimProcessExit(), "the old client's exit must not close the scratch")
        fresh.destroySurface()
    }
}
