import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerSurfaceIOTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-surface-io-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
    }

    override func tearDown() async throws {
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func makeServer() -> ControlServer {
        ControlServer(library: library, actions: AppActions(library: library),
                      settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                      identity: AppIdentity(version: "test", commit: "test"), zmxClient: nil,
                      socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    private func makeSession(split: Bool) throws -> (store: AppStore, session: Session) {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSTemporaryDirectory()))
        session.surface = realizedView(session: session)
        if split {
            store.toggleSplit(session.id)
            let right = realizedView(session: session)
            right.isSplitPane = true
            session.splitSurface = right
        }
        return (store, session)
    }

    private func realizedView(session: Session?) -> GhosttySurfaceView {
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), fontSize: 12, command: "/bin/cat")
        view.session = session
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320), styleMask: [],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        addTeardownBlock { window.orderOut(nil) }
        XCTAssertTrue(view.isRealized)
        return view
    }

    private func set(_ server: ControlServer, _ session: Session, _ watermark: BackgroundWatermark?,
                     pane: StatusPane? = nil) -> ControlResponse {
        server.setSessionBackground(session.id.uuidString, window: nil,
                                    options: ControlSessionBackgroundOptions(watermark: watermark, pane: pane))
    }

    func testAPrimaryWithNoSurfaceIsNotPastedIntoTheSplit() async throws {
        let server = makeServer()
        let (_, session) = try makeSession(split: true)
        session.surface = nil
        let id = session.id.uuidString

        let byID = await server.pasteSessionText(id, window: nil, pane: nil, paneID: session.paneIdentity.uuidString, text: "x")
        let bare = await server.pasteSessionText(id, window: nil, pane: nil, paneID: nil, text: "x")

        XCTAssertEqual(byID.error, "session not realized")
        XCTAssertEqual(bare.error, "session not realized")
    }

    func testRepeatedLabelledSplitsLeaveNoTextFilesBehind() throws {
        let server = makeServer()
        let (store, session) = try makeSession(split: false)
        for _ in 0..<3 {
            store.toggleSplit(session.id)
            let right = realizedView(session: session)
            right.isSplitPane = true
            session.splitSurface = right
            XCTAssertTrue(set(server, session, BackgroundWatermark(kind: .text, text: "PEER"), pane: .right).ok)
            store.closeSplit(session.id)
        }

        let names = try FileManager.default.contentsOfDirectory(atPath: WatermarkStorage.directoryURL().path)
        XCTAssertFalse(names.contains { $0.hasPrefix(session.id.uuidString) })
    }
}
