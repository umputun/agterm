import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRecentTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-recent-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            server = ControlServer(
                library: library,
                actions: AppActions(library: library),
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
        }
        try await super.tearDown()
    }

    func testOpenRoutesToTheWindowHoldingTheWorkspaceWithoutMovingFrontmost() throws {
        let source = try XCTUnwrap(library.activeStore)
        let sourceID = try XCTUnwrap(library.activeWindowID)
        let workspace = source.addWorkspace(name: "project")
        let session = try XCTUnwrap(source.addSession(toWorkspace: workspace.id, cwd: "/tmp", name: "api"))
        let other = library.newWindow()
        let frontmost = library.frontmostWindowID
        source.closeSession(session.id)

        let open = try XCTUnwrap(server.openRecentClosed(nil, window: other.id.uuidString).result?.recentOpen)

        XCTAssertEqual(open.window, sourceID.uuidString)
        XCTAssertNotNil(source.session(withID: session.id))
        XCTAssertNil(library.store(for: other.id)?.session(withID: session.id))
        XCTAssertEqual(library.frontmostWindowID, frontmost)
    }

    func testOpenDuringTheGraceWindowRestoresTheOriginalGroup() throws {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = store.addWorkspace(name: "project")
        let first = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", name: "a"))
        let second = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", name: "b"))
        XCTAssertTrue(store.softCloseSessions([first.id, second.id], grace: 60))

        let open = try XCTUnwrap(server.openRecentClosed(nil, window: nil).result?.recentOpen)

        XCTAssertTrue(open.complete)
        XCTAssertTrue(store.session(withID: first.id) === first)
        XCTAssertTrue(store.session(withID: second.id) === second)
        XCTAssertEqual(server.listRecentClosed().result?.recent, [])
    }
}
