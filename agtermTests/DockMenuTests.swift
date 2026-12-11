import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Focused AppKit coverage for `applicationDockMenu`: these tests build the real `NSMenu`, inspect
/// AppKit's enabled state, and invoke retained `NSMenuItem` targets with a nil sender. Keeping this
/// in-process also lets a test change the frontmost window or modal registry after menu construction,
/// reproducing the stale-action window that a system-Dock XCUITest cannot hold open deterministically.
@MainActor
final class DockMenuTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var delegate: AppDelegate!
    private var registeredWindowIDs: Set<UUID> = []

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-dock-menu-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            delegate = AppDelegate()
            delegate.library = library
            delegate.actions = actions
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            delegate.dockMenuActionTargets.removeAll()
            for id in registeredWindowIDs {
                DashboardControllerRegistry.shared.unregister(id)
                TerminalZoomRegistry.shared.unregister(id)
            }
            delegate = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    // deliberately does NOT cover the shell-free scene: the only obvious probe
    // (`AppDelegate.controlServer == nil`) rides the scene's async `.task`, so it would pass even with
    // the `isHostedUnitTest` branch deleted.
    func testHostProcessStartsWithIsolatedStateAndSocket() throws {
        let environment = ProcessInfo.processInfo.environment
        let statePath = try XCTUnwrap(environment["AGTERM_STATE_DIR"])
        let socketPath = try XCTUnwrap(environment["AGTERM_CONTROL_SOCKET"])

        XCTAssertEqual(environment["AGTERM_HOSTED_TESTS"], "1")
        XCTAssertTrue(agtermApp.isHostedUnitTest)
        XCTAssertFalse(statePath.contains("$("), "Xcode must expand the state build setting before launch")
        XCTAssertFalse(socketPath.contains("$("), "Xcode must expand the socket build setting before launch")
        XCTAssertNotEqual(
            URL(fileURLWithPath: statePath).standardizedFileURL,
            PersistenceStore.defaultDirectory.standardizedFileURL
        )
        XCTAssertNotEqual(
            socketPath,
            ControlResolve.socketPath(stateDir: nil, appSupport: PersistenceStore.defaultDirectory.path)
        )
    }

    func testCapturedActionsBecomeInertAfterWindowCloses() throws {
        let windowA = try activeWindowID()
        var retainedStore: AppStore? = try activeStore()
        weak let weakStore = retainedStore
        let workspaceID = try XCTUnwrap(retainedStore?.currentWorkspaceID)
        var retainedSession: Session? = try XCTUnwrap(retainedStore?.addSession(
            toWorkspace: workspaceID, cwd: "/tmp", name: "closed-target", select: true
        ))
        weak let weakSession = retainedSession
        var retainedSurface: DockMenuTestSurface? = DockMenuTestSurface()
        weak let weakSurface = retainedSurface
        retainedSession?.surface = retainedSurface
        _ = try XCTUnwrap(retainedStore?.addSession(
            toWorkspace: workspaceID, cwd: "/tmp", name: "closed-current", select: true
        ))
        let windowB = library.newWindow(name: "window B").id
        let windowBSession = try XCTUnwrap(library.store(for: windowB)?.activeSession?.id)
        let dashboard = DashboardController()
        register(windowA, dashboard: dashboard, zoom: TerminalZoomController())
        library.frontmostWindowID = windowA

        let menu = try dockMenu()
        let sessionItem = try item(
            "closed-target — workspace 1",
            in: submenu("Recent Sessions", in: menu)
        )
        let sessionCount = retainedStore?.workspaces.flatMap(\.sessions).count
        library.closeWindow(windowA)
        XCTAssertNil(library.store(for: windowA))

        for title in ["New Session", "Quick Terminal", "Dashboard"] {
            try invokeWithNilSender(try item(title, in: menu))
        }
        XCTAssertEqual(retainedStore?.workspaces.flatMap(\.sessions).count, sessionCount)
        XCTAssertFalse(QuickTerminalController.shared.isVisible)
        XCTAssertFalse(dashboard.isOpen)
        XCTAssertEqual(library.frontmostWindowID, windowB)

        retainedStore?.cancelPendingSave()
        retainedStore = nil
        retainedSession = nil
        retainedSurface = nil
        XCTAssertNil(weakStore, "Dock targets must not retain a closed window's store")
        XCTAssertNil(weakSession, "Dock targets must capture a session id, not retain the session")
        XCTAssertNil(weakSurface, "Dock targets must not prolong a closed session's surface lifetime")
        try invokeWithNilSender(sessionItem)
        XCTAssertEqual(library.store(for: windowB)?.activeSession?.id, windowBSession)
    }

    private func register(
        _ windowID: UUID,
        dashboard: DashboardController? = nil,
        zoom: TerminalZoomController? = nil
    ) {
        registeredWindowIDs.insert(windowID)
        if let dashboard { DashboardControllerRegistry.shared.register(windowID, controller: dashboard) }
        if let zoom { TerminalZoomRegistry.shared.register(windowID, controller: zoom) }
    }

    private func dockMenu() throws -> NSMenu {
        try XCTUnwrap(delegate.applicationDockMenu(NSApp))
    }

    private func activeStore() throws -> AppStore {
        try XCTUnwrap(library.activeStore)
    }

    private func activeWindowID() throws -> UUID {
        try XCTUnwrap(library.activeWindowID)
    }

    private func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first { $0.title == title }, "missing menu item '\(title)'")
    }

    private func submenu(_ title: String, in menu: NSMenu) throws -> NSMenu {
        try XCTUnwrap(try item(title, in: menu).submenu, "missing submenu '\(title)'")
    }

    private func invokeWithNilSender(_ item: NSMenuItem) throws {
        let action = try XCTUnwrap(item.action)
        let target = try XCTUnwrap(item.target)
        XCTAssertTrue(NSApp.sendAction(action, to: target, from: nil),
                      "AppKit should dispatch the retained Dock target with a nil sender")
    }
}

@MainActor
private final class DockMenuTestSurface: TerminalSurface {
    let paneToken = ""
    let isRealized = true

    func teardown() {}
    func promoteToPrimaryPane() {}
}
