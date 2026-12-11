import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerCompanionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var settings: SettingsModel!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-companion-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
            server = ControlServer(library: library, actions: actions, settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                                   socketPath: stateDir.appendingPathComponent("control.sock").path)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server = nil
            settings = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testARemoteRowWithNoOriginBindingCreatesNothing() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let remote = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory(), remoteHost: "far"))

        let reply = await server.createCompanion(remote.id.uuidString, options: CompanionOptions(), window: nil)
        let copy = await server.duplicateAsCompanion(remote.id.uuidString, window: nil, select: true)

        XCTAssertEqual(reply.error, "the remote session is not attached")
        XCTAssertEqual(copy.error, "the remote session is not attached")
        XCTAssertTrue(store.companions(of: remote.id).isEmpty)
    }

    // a child named before its parent was archived on its own, so reopening the parent lost the child
    func testAHardBatchNamingTheChildFirstKeepsTheGroupInOneRecentEntry() throws {
        settings.setCloseGraceUndoEnabled(false)
        let (store, parent, children) = try group()

        let reply = server.closeSessions([children[1].id.uuidString, parent.id.uuidString], window: nil)

        XCTAssertEqual(reply.result?.closed, ([parent] + children).map(\.id.uuidString))
        let entries = library.recentClosedItems.filter { $0.session?.snapshot.id == children[1].id }
        XCTAssertTrue(entries.isEmpty, "the child rides the parent's entry")
        let entry = try XCTUnwrap(library.recentClosedItems.first { $0.session?.snapshot.id == parent.id })
        XCTAssertNotNil(library.reopenRecentClosedReportingWindow(entry.id))
        XCTAssertEqual(store.companions(of: parent.id).map(\.id), children.map(\.id))
    }

    private func addSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        return (store, try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory())))
    }

    private func group() throws -> (AppStore, Session, [Session]) {
        let (store, parent) = try addSession()
        let children = try (0..<2).map { _ in try store.addCompanion(to: parent.id, options: CompanionOptions(select: false)).get() }
        return (store, parent, children)
    }
}
