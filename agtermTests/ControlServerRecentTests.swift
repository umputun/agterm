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

    // another Mac's reopen waited 20 s for a session it could not attach while its hidden split had no shell
    func testAReopenForAnotherMacStartsTheHiddenSplitsItBringsBack() throws {
        server = ControlServer(library: library, actions: AppActions(library: library),
                               settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                               identity: AppIdentity(version: "9.9.9", commit: "testsha"), launchRestoreMode: .live,
                               socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        let store = try XCTUnwrap(library.activeStore)
        let parent = try XCTUnwrap(store.addSession(toWorkspace: store.addWorkspace(name: "project").id, cwd: "/tmp"))
        store.setSplitVisibility(parent.id, shown: true)
        store.setSplitVisibility(parent.id, shown: false)
        let companion = try store.addCompanion(to: parent.id).get()
        store.closeSession(companion.id)
        let entry = try XCTUnwrap(library.recentClosedItems.first).id.uuidString
        store.closeSession(parent.id)

        XCTAssertTrue(server.openRecentClosed(entry, window: nil, attachPending: true).ok)

        let reopened = try XCTUnwrap(store.session(withID: parent.id))
        XCTAssertFalse(reopened.isSplit)
        XCTAssertNotNil(reopened.splitPaneIdentity)
        XCTAssertEqual(reopened.hiddenSplitToStart, reopened.splitPaneIdentity)

        reopened.hiddenSplitToStart = nil
        store.closeSession(companion.id)
        XCTAssertTrue(server.openRecentClosed(nil, window: nil, attachPending: true).ok)
        XCTAssertNil(reopened.hiddenSplitToStart)

        let url = try XCTUnwrap(URL(string: "https://example.com/"))
        let page = try store.addPageCompanion(to: parent.id, overlay: HtmlOverlay(source: .url(url))).get()
        store.closeSession(page.id)
        XCTAssertTrue(server.openRecentClosed(nil, window: nil, attachPending: true).ok)
        XCTAssertEqual(reopened.hiddenSplitToStart, reopened.splitPaneIdentity)
    }
}
