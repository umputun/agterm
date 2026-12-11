import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for the row indent: macOS 27 reserves more leading room for the disclosure triangle than
/// it draws, and `SidebarOutlineView.frameOfCell` trims the surplus. The tight-gap cases only hold on that
/// version; the indent, the trailing edge, and the no-change promise below the gate hold everywhere.
@MainActor
final class SidebarRowIndentTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var window: NSWindow!
    private var scroll: NSScrollView!
    private var outline: SidebarOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!
    private var stub: StubOutlineData!
    private var pairWindow: NSWindow!

    private static let sidebarWidth: CGFloat = 240
    private static let indentationPerLevel: CGFloat = 14

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-row-indent-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            stub = StubOutlineData()
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            window?.orderOut(nil)
            pairWindow?.orderOut(nil)
            window = nil
            pairWindow = nil
            GhosttyApp.shared.setHiddenInterfaceElements([])
            GhosttyApp.shared.setSidebarDensity(.standard)
            GhosttyApp.shared.setFlaggedViewLayout(.flat)
            scroll = nil
            outline = nil
            coordinator = nil
            actions = nil
            library = nil
            stub = nil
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
        outline.dataSource = coordinator
        outline.delegate = coordinator
        configure(outline)

        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: 400))
        scroll.documentView = outline
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.sidebarWidth, height: 400),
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

/// Outline content for the paired comparison: an expandable parent with one child, then a level-0 leaf
/// standing in for a flagged-mode row.
private final class StubOutlineData: NSObject, NSOutlineViewDataSource {
    final class Node: NSObject {
        let children: [Node]
        init(children: [Node] = []) { self.children = children }
    }

    static let parentRow = 0
    static let leafRow = 2

    let roots = [Node(children: [Node()]), Node()]

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? Node)?.children.isEmpty ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? {
        ""
    }
}
