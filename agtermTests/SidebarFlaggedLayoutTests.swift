import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class SidebarFlaggedLayoutTests: XCTestCase {
    /// Counts full reloads; a rebuild that only adds or removes session rows edits them in place without one.
    private final class CountingOutlineView: NSOutlineView {
        var reloads = 0

        override func reloadData() {
            reloads += 1
            super.reloadData()
        }
    }

    @MainActor
    private struct Sidebar {
        let window: NSWindow
        let outline: CountingOutlineView
        let coordinator: WorkspaceSidebar.Coordinator

        /// What `updateNSView` does on every observed store change.
        func update() {
            coordinator.reconcile()
            coordinator.syncSelection()
        }

        var selectedSessionIDs: [UUID] {
            outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? SidebarNode)?.id }
        }

        func accessibilityLabel(ofSession id: UUID) throws -> String? {
            let row = try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id })
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView)
            return try XCTUnwrap(cell.textField).accessibilityLabel()
        }

        func badge(ofWorkspace id: UUID) -> Int? {
            let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id }
            return row.flatMap { outline.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SidebarCellView }?.badge.count
        }

        var rows: [String] {
            (0..<outline.numberOfRows).map { row in
                let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView
                let kind = (outline.item(atRow: row) as? SidebarNode)?.kind == .workspace ? "ws" : "s"
                return "\(kind):\(cell?.textField?.stringValue ?? "")"
            }
        }
    }

    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var model: SettingsModel!
    private var sidebars: [Sidebar] = []

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-flagged-layout-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            model = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            for sidebar in sidebars { sidebar.window.orderOut(nil) }
            sidebars = []
            GhosttyApp.shared.setFlaggedViewLayout(.flat)
            model = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testFlatListEditsFlaggedRowsWithoutAReload() throws {
        try assertFlaggedListEditsInPlace(layout: .flat)
    }

    func testSessionAddAndCloseEditRowsWithoutAReload() throws {
        let store = try seededStore()
        let sidebar = mount(store)
        let reloads = sidebar.outline.reloads
        let beta = try XCTUnwrap(store.namedWorkspaces.first { $0.name == "Beta" })
        let b2 = try XCTUnwrap(store.addSession(toWorkspace: beta.id, cwd: "/tmp", name: "b2", select: false))
        sidebar.update()
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a2", "ws:Beta", "s:b1", "s:b2", "ws:Gamma", "s:c1"])

        _ = store.closeSession(b2.id)
        sidebar.update()
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a2", "ws:Beta", "s:b1", "ws:Gamma", "s:c1"])

        _ = store.closeSession(try XCTUnwrap(beta.sessions.first).id)
        sidebar.update()
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a2", "ws:Beta", "ws:Gamma", "s:c1"])
        func betaCell() -> SidebarCellView? {
            sidebar.outline.view(atColumn: 0, row: 3, makeIfNecessary: true) as? SidebarCellView
        }
        try XCTUnwrap(betaCell()).setAddButtonVisible(true)
        let b3 = try XCTUnwrap(store.addSession(toWorkspace: beta.id, cwd: "/tmp", name: "b3", select: false))
        sidebar.update()
        XCTAssertEqual(try XCTUnwrap(betaCell()?.addButton).isHidden, false, "a second click on + must add another session")
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a2", "ws:Beta", "s:b3", "ws:Gamma", "s:c1"])
        XCTAssertEqual(sidebar.outline.reloads, reloads)

        _ = store.closeSession(b3.id)
        sidebar.update()
        sidebar.outline.collapseItem(sidebar.outline.item(atRow: 3))
        try XCTUnwrap(betaCell()).setAddButtonVisible(true)
        XCTAssertNotNil(store.addSession(toWorkspace: beta.id, cwd: "/tmp", name: "b4"))
        sidebar.update()
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a2", "ws:Beta", "s:b4", "ws:Gamma", "s:c1"])
        XCTAssertEqual(try XCTUnwrap(betaCell()?.addButton).isHidden, false, "a folded workspace must keep its + too")
    }

    func testRowsChangedUnderACollapsedWorkspaceShowWhenItOpens() throws {
        let store = try seededStore()
        let alpha = try XCTUnwrap(store.namedWorkspaces.first)
        let sidebar = mount(store)
        let alphaNode = try XCTUnwrap(sidebar.outline.item(atRow: 0))
        sidebar.outline.collapseItem(alphaNode)

        _ = try XCTUnwrap(store.addSession(toWorkspace: alpha.id, cwd: "/tmp", name: "a3", select: false))
        _ = store.closeSession(alpha.sessions[1].id)
        sidebar.update()
        sidebar.outline.expandItem(alphaNode)

        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a3", "ws:Beta", "s:b1", "ws:Gamma", "s:c1"])
    }

    func testAProjectionShowsOnlyItsMembersUnderTheirWorkspacesWhateverIsFlagged() throws {
        GhosttyApp.shared.setFlaggedViewLayout(.flat)
        let store = try seededStore()
        let sidebar = mount(store)
        let a2 = try XCTUnwrap(store.namedWorkspaces[0].sessions.last)
        let c1 = try XCTUnwrap(store.namedWorkspaces[2].sessions.first)
        XCTAssertTrue(store.setProjection("mine", targets: [a2.id.uuidString, c1.id.uuidString]).ok)
        try store.showProjection("mine")
        sidebar.update()
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a2", "ws:Gamma", "s:c1"])

        store.applySidebarViewMode(.toggle)
        sidebar.update()
        XCTAssertEqual(sidebar.rows, ["ws:Alpha", "s:a1", "s:a2", "ws:Beta", "s:b1", "ws:Gamma", "s:c1"])
    }

    private func assertFlaggedListEditsInPlace(layout: FlaggedViewLayout) throws {
        let store = try seededStore()
        store.setSidebarMode(.flagged)
        model.setFlaggedViewLayout(layout)
        let sidebar = mount(store)
        let reloads = sidebar.outline.reloads
        func row(_ session: String, _ workspace: String) -> String {
            layout == .flat ? "s:\(session) : \(workspace)" : "s:\(session)"
        }
        let alpha = try XCTUnwrap(store.namedWorkspaces.first { $0.name == "Alpha" })
        let beta = try XCTUnwrap(store.namedWorkspaces.first { $0.name == "Beta" })
        let gamma = try XCTUnwrap(store.namedWorkspaces.first { $0.name == "Gamma" })
        let a1 = try XCTUnwrap(alpha.sessions.first)
        let b1 = try XCTUnwrap(beta.sessions.first)
        let c1 = try XCTUnwrap(gamma.sessions.first)
        XCTAssertEqual(sidebar.selectedSessionIDs, [a1.id])
        XCTAssertEqual(sidebar.rows, [row("a1", "Alpha"), row("c1", "Gamma")])

        store.setFlag(true, forSession: b1.id)
        store.renameWorkspace(gamma.id, to: "Delta")
        sidebar.update()
        XCTAssertEqual(sidebar.rows, [row("a1", "Alpha"), row("c1", "Delta"), row("b1", "Beta")])

        _ = store.closeSession(a1.id)
        let replacement = try XCTUnwrap(store.selectedSessionID)
        let multiSelection = store.sidebarSelectionIDs
        sidebar.update()
        XCTAssertEqual(sidebar.rows, [row("c1", "Delta"), row("b1", "Beta")])
        XCTAssertEqual(store.selectedSessionID, replacement)
        XCTAssertEqual(store.sidebarSelectionIDs, multiSelection)
        XCTAssertEqual(sidebar.selectedSessionIDs, [replacement])

        store.setFlag(false, forSession: c1.id)
        sidebar.update()
        XCTAssertEqual(sidebar.rows, [row("b1", "Beta")])
        XCTAssertEqual(sidebar.selectedSessionIDs, store.selectedSessionID.map { [$0] } ?? [])
        XCTAssertEqual(sidebar.outline.reloads, reloads)
    }

    /// Alpha [a1 flagged, a2], Beta [b1], Gamma [c1 flagged], with a1 selected.
    private func seededStore() throws -> AppStore {
        let store = try XCTUnwrap(library.activeStore)
        let alpha = try XCTUnwrap(store.workspaces.first)
        store.renameWorkspace(alpha.id, to: "Alpha")
        let a1 = try XCTUnwrap(alpha.sessions.first)
        store.renameSession(a1.id, to: "a1")
        let a2 = try XCTUnwrap(store.addSession(toWorkspace: alpha.id, cwd: "/tmp"))
        store.renameSession(a2.id, to: "a2")
        let beta = store.addWorkspace(name: "Beta")
        let b1 = try XCTUnwrap(store.addSession(toWorkspace: beta.id, cwd: "/tmp"))
        store.renameSession(b1.id, to: "b1")
        let gamma = store.addWorkspace(name: "Gamma")
        let c1 = try XCTUnwrap(store.addSession(toWorkspace: gamma.id, cwd: "/tmp"))
        store.renameSession(c1.id, to: "c1")
        store.setFlag(true, forSession: a1.id)
        store.setFlag(true, forSession: c1.id)
        store.selectSession(a1.id)
        return store
    }

    /// Mounts a real outline + Coordinator with the same first-build sequence as `makeNSView`.
    private func mount(_ store: AppStore) -> Sidebar {
        let outline = CountingOutlineView()
        let coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.headerView = nil
        outline.rowSizeStyle = .custom
        outline.rowHeight = AppSettings.sidebarRowHeight(fontSize: GhosttyApp.shared.sidebarFontSize)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        let scroll = SidebarScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))
        scroll.documentView = outline
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false // see SidebarStatusBlinkTests for why
        window.contentView = scroll

        coordinator.outlineView = outline
        coordinator.renameController.outlineView = outline
        coordinator.seedExpansionFromModel()
        coordinator.rebuildAndReload()
        coordinator.syncSelection()
        let sidebar = Sidebar(window: window, outline: outline, coordinator: coordinator)
        sidebars.append(sidebar)
        return sidebar
    }
}
