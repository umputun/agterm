import AppKit
import XCTest
@testable import agterm
import agtermCore

private final class PointerWindow: NSWindow {
    var pointer = NSPoint(x: -1, y: -1)
    override var isKeyWindow: Bool { true }
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
}

@MainActor
final class SidebarRowIndentTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var window: PointerWindow!
    private var scroll: NSScrollView!
    private var outline: SidebarOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!

    private static let sidebarWidth: CGFloat = 240
    private static let indentationPerLevel: CGFloat = 14

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-row-indent-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            window?.orderOut(nil)
            window = nil
            GhosttyApp.shared.setHiddenInterfaceElements([])
            GhosttyApp.shared.setSidebarDensity(.standard)
            GhosttyApp.shared.setFlaggedViewLayout(.flat)
            scroll = nil
            outline = nil
            coordinator = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testFoldsAndReloadsLeaveEachExpandableRowOneTriangleAndFreeTheRest() throws {
        let store = try XCTUnwrap(library.activeStore)
        let parent = try XCTUnwrap(store.activeSession)
        _ = try store.addCompanion(to: parent.id).get()
        try buildSidebar()
        let workspace = try XCTUnwrap(outline.item(atRow: try workspaceRow()))
        outline.expandItem(outline.item(atRow: try row(of: parent.id)))

        let seen = NSHashTable<NSView>.weakObjects()
        for _ in 0 ..< 4 {
            try autoreleasepool {
                outline.collapseItem(workspace)
                outline.layoutSubtreeIfNeeded()
                outline.expandItem(workspace)
                try assertOneWorkingTrianglePerExpandableRow(collectingInto: seen)
                coordinator.rebuildAndReload()
                try assertOneWorkingTrianglePerExpandableRow(collectingInto: seen)
                RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            }
        }
        // the outline only copies triangles on macOS 27+, the version AppKit's leak was verified on
        guard #available(macOS 27.0, *) else { return }
        XCTAssertLessThanOrEqual(seen.allObjects.count, 2 * outline.numberOfRows,
                                 "triangles from earlier folds and reloads should be freed, not kept alive")
    }

    func testAWorkspaceDrawsATriangleOnlyWhileItHoldsSessions() throws {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = store.addWorkspace(name: "Slack TODO")
        try buildSidebar()
        XCTAssertEqual(try triangleCount(of: workspace.id), 0)
        XCTAssertEqual(try triangleCount(of: XCTUnwrap(store.namedWorkspaces.first { !$0.sessions.isEmpty }).id), 1)
        let emptyRowX = outline.frameOfCell(atColumn: 0, row: try row(of: workspace.id)).minX

        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", select: false))
        coordinator.reconcile()
        XCTAssertEqual(try triangleCount(of: workspace.id), 1)
        XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: try row(of: workspace.id)).minX, emptyRowX)

        store.closeSession(session.id)
        coordinator.reconcile()
        XCTAssertEqual(try triangleCount(of: workspace.id), 0)
    }

    func testTheAddButtonFollowsThePointerWhenRowsMoveUnderIt() throws {
        let store = try XCTUnwrap(library.activeStore)
        let above = try XCTUnwrap(store.namedWorkspaces.first)
        let target = store.addWorkspace(name: "target")
        try buildSidebar()
        let rect = outline.rect(ofRow: try row(of: target.id))
        window.pointer = outline.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let enter = try XCTUnwrap(NSEvent.enterExitEvent(
            with: .mouseEntered, location: window.pointer, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        try cell(of: target.id).mouseEntered(with: enter)
        window.layoutIfNeeded()
        let shown = try XCTUnwrap(cell(of: target.id).addButton)
        window.pointer = shown.convert(NSPoint(x: shown.bounds.midX, y: shown.bounds.midY), to: nil)
        func assertClickAdds(_ message: String) throws {
            coordinator.reconcile()
            window.layoutIfNeeded()
            let button = try XCTUnwrap(cell(of: target.id).addButton)
            XCTAssertTrue(window.contentView?.hitTest(window.pointer) === button, message)
        }

        let first = try XCTUnwrap(store.addSession(toWorkspace: target.id, cwd: "/tmp", select: false))
        try assertClickAdds("first session in an open workspace")
        store.renameWorkspace(target.id, to: "renamed")
        try assertClickAdds("rename")
        store.closeSession(first.id)
        coordinator.reconcile()
        outline.collapseItem(outline.item(atRow: try row(of: target.id)))
        XCTAssertNotNil(store.addSession(toWorkspace: target.id, cwd: "/tmp", select: false))
        try assertClickAdds("first session in a folded workspace")

        XCTAssertNotNil(store.addSession(toWorkspace: above.id, cwd: "/tmp", select: false))
        coordinator.reconcile()
        window.layoutIfNeeded()
        XCTAssertTrue(try XCTUnwrap(cell(of: target.id).addButton).isHidden, "the row moved away from the pointer")
    }

    private func cell(of id: UUID) throws -> SidebarCellView {
        try XCTUnwrap(outline.view(atColumn: 0, row: try row(of: id), makeIfNecessary: true) as? SidebarCellView)
    }

    private func triangleCount(of id: UUID) throws -> Int {
        let rowView = try XCTUnwrap(outline.rowView(atRow: try row(of: id), makeIfNecessary: true))
        return rowView.subviews.filter { $0.identifier == NSOutlineView.disclosureButtonIdentifier }.count
    }

    private func assertOneWorkingTrianglePerExpandableRow(collectingInto seen: NSHashTable<NSView>) throws {
        outline.layoutSubtreeIfNeeded()
        for row in 0 ..< outline.numberOfRows {
            let item = outline.item(atRow: row)
            let rowView = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: false))
            let triangles = rowView.subviews.compactMap { $0 as? NSButton }
                .filter { $0.identifier == NSOutlineView.disclosureButtonIdentifier }
            triangles.forEach(seen.add)
            guard outline.isExpandable(item), !outline.frameOfOutlineCell(atRow: row).isEmpty else {
                XCTAssertTrue(triangles.isEmpty, "row \(row) is not expandable")
                continue
            }
            XCTAssertEqual(triangles.count, 1, "row \(row) should keep exactly one triangle")
            if let triangle = triangles.first {
                XCTAssertEqual(triangle.state == .on, outline.isItemExpanded(item), "row \(row) triangle state")
                XCTAssertTrue(triangle.target === outline, "row \(row) triangle must toggle this outline")
                XCTAssertEqual(rowView.convert(triangle.frame, to: outline).minX, outline.frameOfOutlineCell(atRow: row).minX,
                               "row \(row) triangle position")
            }
        }
    }

    private func workspaceRow() throws -> Int {
        try row(ofKind: .workspace)
    }

    private func row(of id: UUID) throws -> Int {
        outline.layoutSubtreeIfNeeded()
        return try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id })
    }

    private func row(ofKind kind: SidebarNode.Kind) throws -> Int {
        outline.layoutSubtreeIfNeeded()
        return try XCTUnwrap((0..<outline.numberOfRows).first { index in
            (outline.item(atRow: index) as? SidebarNode)?.kind == kind
        }, "the outline should show a \(kind) row")
    }

    /// Mirrors `WorkspaceSidebar.makeNSView`: the reserved leading strip depends on the outline's style and
    /// indentation, so a default-configured outline would measure something the app never renders.
    private func buildSidebar() throws {
        let store = try XCTUnwrap(library.activeStore)
        outline = SidebarOutlineView()
        coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        coordinator.foldBack.mouseButtonsDown = { false }
        outline.dataSource = coordinator
        outline.delegate = coordinator
        configure(outline)

        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: 400))
        scroll.documentView = outline
        window = PointerWindow(contentRect: NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: 400),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll

        coordinator.outlineView = outline
        coordinator.renameController.outlineView = outline
        coordinator.seedExpansionFromModel()
        coordinator.rebuildAndReload()
        outline.expandItem(nil, expandChildren: true)
        outline.sizeLastColumnToFit()
        outline.layoutSubtreeIfNeeded()
    }

    private func configure(_ outline: NSOutlineView) {
        outline.headerView = nil
        outline.rowSizeStyle = .custom
        outline.rowHeight = AppSettings.sidebarRowHeight(fontSize: GhosttyApp.shared.sidebarFontSize)
        outline.indentationPerLevel = Self.indentationPerLevel
        outline.style = .plain
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
    }
}
