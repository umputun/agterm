import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for the sidebar row's name tooltip: it appears only while the label is too narrow to
/// show the whole name, and clears again once the name fits.
@MainActor
final class SidebarRowViewsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var window: NSWindow!
    private var scroll: NSScrollView!
    private var outline: SidebarOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!
    private var savedHiddenElements: Set<InterfaceElement> = []

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-row-views-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            savedHiddenElements = GhosttyApp.shared.hiddenInterfaceElements
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            GhosttyApp.shared.setHiddenInterfaceElements(savedHiddenElements)
            window?.orderOut(nil)
            window = nil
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

    func testStructuralChangeWaitsForRenameToFinish() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        buildSidebar(for: store)
        let field = try beginRename(sessionNode(session.id))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.string = "unfinished"
        let added = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/new"))

        coordinator.reconcile()
        XCTAssertTrue(field.currentEditor() === editor)
        XCTAssertEqual(editor.string, "unfinished")
        XCTAssertFalse((0..<outline.numberOfRows).contains { (outline.item(atRow: $0) as? SidebarNode)?.id == added.id })

        field.stringValue = "renamed"
        try endRename(field)
        await drainRenameCallback()
        XCTAssertEqual(session.customName, "renamed")
        XCTAssertGreaterThanOrEqual(outline.row(forItem: try sessionNode(added.id)), 0)
    }

    func testDeletedRenamedSessionDoesNotRenameAnotherRow() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let other = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/other"))
        store.renameSession(other.id, to: "other")
        buildSidebar(for: store)
        let field = try beginRename(sessionNode(session.id))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.string = "removed"
        store.closeSession(session.id)

        coordinator.reconcile()
        XCTAssertTrue(field.currentEditor() === editor)
        field.stringValue = "removed"
        try endRename(field)
        await drainRenameCallback()
        XCTAssertNil(store.session(withID: session.id))
        XCTAssertEqual(other.customName, "other")
        XCTAssertGreaterThanOrEqual(outline.row(forItem: try sessionNode(other.id)), 0)
    }

    func testDetachedSidebarEditorIgnoresMouseDown() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        buildSidebar(for: store)
        let field = try beginRename(sessionNode(session.id))
        let editor = try XCTUnwrap(field.currentEditor() as? SidebarNameFieldEditor)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 1, clickCount: 2, pressure: 1))
        outline.reloadData()
        XCTAssertNil(editor.window)
        editor.mouseDown(with: event)
        await drainRenameCallback()
    }

    // a status change right after clearing the info line left the name above the row's center for good (#1351)
    func testStatusChangeAfterClearingInfoKeepsRowContentAligned() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        store.setInfo(try SessionInfo.make(source: "working", markdown: false, hideAfter: 0).get(), forSession: session.id)
        buildSidebar(for: store)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        let row = outline.row(forItem: try sessionNode(session.id))
        let rowView = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: true))
        let withInfo = rowView.frame.height

        store.setInfo(nil, forSession: session.id)
        coordinator.reconcile()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        store.setAgentIndicator(AgentIndicator(status: .completed), forSession: session.id)
        coordinator.reconcile()

        let plain = outline.rect(ofRow: row).height
        XCTAssertLessThan(plain, withInfo)
        let deadline = Date().addingTimeInterval(5)
        while rowView.frame.height != plain, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(rowView.frame.height, plain)
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: false))
        XCTAssertEqual(cell.frame.height, plain)
    }

    private func sessionNode(_ id: UUID) throws -> SidebarNode {
        try XCTUnwrap((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? SidebarNode }
            .first { $0.kind == .session && $0.id == id })
    }

    private func beginRename(_ node: SidebarNode) throws -> NSTextField {
        coordinator.renameController.beginEditing(node: node)
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: outline.row(forItem: node), makeIfNecessary: true) as? NSTableCellView)
        return try XCTUnwrap(cell.textField)
    }

    private func endRename(_ field: NSTextField, cancelled: Bool = false) throws {
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.string = field.stringValue
        if cancelled {
            XCTAssertTrue(coordinator.renameController.control(field, textView: editor,
                doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        } else {
            XCTAssertTrue(field.window?.makeFirstResponder(nil) == true)
        }
    }

    private func drainRenameCallback() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func buildSidebar(for store: AppStore) {
        outline = SidebarOutlineView()
        coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.headerView = nil
        outline.rowSizeStyle = .custom
        outline.rowHeight = AppSettings.sidebarRowHeight(fontSize: GhosttyApp.shared.sidebarFontSize)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: Self.narrowSidebar, height: 400))
        scroll.documentView = outline
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.narrowSidebar, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
        // over-releases a window the registry may still hold, crashing the host at autorelease-pool pop
        window.isReleasedWhenClosed = false
        window.contentView = scroll

        coordinator.outlineView = outline
        coordinator.renameController.outlineView = outline
        coordinator.seedExpansionFromModel()
        coordinator.reconcile()
        setSidebarWidth(Self.narrowSidebar)
    }

    /// Both widths these tests use must stay inside the divider's own 160...560 range, or a truncation
    /// threshold that no drag can actually clear would still pass here.
    private static let narrowSidebar: CGFloat = 240

    /// Drives the width the way a divider drag does: the column tracks the outline, and the row views retile
    /// off that. Without it the column keeps its default width and every row measures the same regardless of
    /// the window, which makes a truncation assertion pass for the wrong reason.
    private func setSidebarWidth(_ width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 400))
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        outline.frame = NSRect(x: 0, y: 0, width: width, height: outline.frame.height)
        outline.sizeLastColumnToFit()
        outline.layoutSubtreeIfNeeded()
    }
}
