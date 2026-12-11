import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerStatusSoundTests: XCTestCase {
    private final class Viewer: PresentationSink {
        var frames: [PresentationFrame] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }
        func close(_: PresentationHub.CloseReason) {}
        var sounds: [PresentationSound] { frames.compactMap { if case .sound(let sound) = $0.body { sound } else { nil } } }
    }

    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var server: ControlServer!
    private var player: StatusSoundPlayer!
    private var sound: RecordingSound!
    private var playbackBarrier: RecordingSound!
    private var gate: StatusSoundResolutionGate!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-status-\(UUID().uuidString)")
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        sound = try XCTUnwrap(RecordingSound(contentsOfFile: "/System/Library/Sounds/Tink.aiff", byReference: true))
        playbackBarrier = try XCTUnwrap(RecordingSound(contentsOfFile: "/System/Library/Sounds/Tink.aiff", byReference: true))
    }

    override func tearDown() async throws {
        gate?.release.signal()
        server = nil
        player = nil
        settings = nil
        library = nil
        sound = nil
        playbackBarrier = nil
        gate = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testActiveTargetStaysBoundDuringSelectionChange() async throws {
        makeServer(resolvedSound: sound)
        let store = try XCTUnwrap(library.activeStore)
        let original = try XCTUnwrap(store.activeSession)
        let other = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        store.selectSession(original.id)
        let pending = Task { await self.update() }
        await fulfillment(of: [gate.started], timeout: 2)
        store.selectSession(other.id)
        gate.release.signal()
        let response = await pending.value
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.result?.id, original.id.uuidString)
        XCTAssertEqual(original.agentIndicator.status, .blocked)
        XCTAssertEqual(other.agentIndicator.status, .idle)
        await fulfillment(of: [sound.log.playCalled], timeout: 2)
        XCTAssertEqual(sound.log.calls.map(\.selector), ["stop", "play"])
    }

    func testABlockSetDuringResolutionStaysShownAndTheWriteStillPlays() async throws {
        makeServer(resolvedSound: sound)
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        session.hasSplit = true
        let pending = Task { await self.update(status: .completed, pane: .left) }
        await fulfillment(of: [gate.started], timeout: 2)
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .right), forSession: session.id)
        gate.release.signal()
        let response = await pending.value
        XCTAssertTrue(response.ok)
        XCTAssertEqual(session.agentIndicator.status, .blocked)
        XCTAssertEqual(session.agentIndicator.statusPane, .right)
        await fulfillment(of: [sound.log.playCalled], timeout: 2)
    }

    func testAFollowingPanesSoundPlaysOnThePresenterInsteadOfHere() async throws {
        makeServer(resolvedSound: sound)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let viewer = try present(session)
        let response = await update(soundName: "Tink")
        XCTAssertTrue(response.ok)
        XCTAssertEqual(session.agentIndicator.status, .blocked)
        XCTAssertEqual(viewer.sounds, [PresentationSound(name: "Tink")])
        await assertNoPlayback()
    }

    private func present(_ session: Session, role: ZmxLeadRole = .follower) throws -> Viewer {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        let notice = try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1"))
        _ = ZmxLeadBook.shared.apply(notice, pane: session.paneIdentity)
        server.attachPresentationHub()
        let viewer = Viewer()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .presenter)
        let id = try server.presentationHub.subscribe(session: session.id, hello: hello, sink: viewer) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        server.presentationHub.receive(PresentationFrame(gen: viewer.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        XCTAssertTrue(server.presentationHub.hasPresenter(session: session.id))
        return viewer
    }

    private func makeServer(resolvedSound: NSSound?) {
        let gate = StatusSoundResolutionGate(sound: resolvedSound)
        self.gate = gate
        let barrier = playbackBarrier
        player = StatusSoundPlayer(resolve: { name in
            if name == "barrier" { return barrier }
            return name == "held" ? gate.resolve() : resolvedSound
        })
        server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                               identity: AppIdentity(version: "test", commit: "test"),
                               statusSoundPlayer: player,
                               socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    private func assertNoPlayback(file: StaticString = #filePath, line: UInt = #line) async {
        let action = await player.action(for: "barrier")
        action?()
        await fulfillment(of: [playbackBarrier.log.playCalled], timeout: 2)
        XCTAssertTrue(sound.log.calls.isEmpty, file: file, line: line)
    }

    private func update(target: String? = nil, soundName: String? = "held", status: AgentStatus = .blocked,
                        pane: StatusPane? = nil, paneID: String? = nil, ifIdle: Bool = false) async -> ControlResponse {
        let update = ControlSessionStatusUpdate(status: status, blink: nil, autoReset: nil, sound: soundName, pane: pane,
                                                paneID: paneID, ifIdle: ifIdle)
        return await server.setSessionStatus(target, window: nil, update: update)
    }
}
