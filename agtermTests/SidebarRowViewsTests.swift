import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for live sidebar rows: an in-progress rename across structural changes, and row layout when
/// the info line goes away.
@MainActor
final class SidebarRowViewsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var window: NSWindow!
    private var scroll: NSScrollView!
    private var outline: SidebarOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-row-views-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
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

    func testAMouseRenameKeepsTheKeyboardFromARunningFocusRetry() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        buildSidebar(for: store)
        let surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        defer { surface.teardown(); surface.removeFromSuperview() }
        window.contentView?.addSubview(surface)
        session.surface = surface
        actions.focusSplitPane(session, wantSplit: false)
        XCTAssertTrue(window.firstResponder === surface)
        let running = try XCTUnwrap(actions.focusGeneration[library.windowID(forSession: session.id) ?? session.id])
        let active = actions.activeFocusGeneration

        let node = try sessionNode(session.id)
        coordinator.beginMouseRename(of: node)
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: outline.row(forItem: node), makeIfNecessary: true) as? NSTableCellView)
        actions.focusSplitPane(session, wantSplit: false, attempt: 1, generation: running)
        XCTAssertNotNil(cell.textField?.currentEditor())
        actions.focusActiveSession(attempt: 1, generation: active)
        XCTAssertNotNil(cell.textField?.currentEditor())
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
        let plain = outline.rect(ofRow: row).height
        XCTAssertLessThan(plain, withInfo)
        XCTAssertEqual(rowView.frame.height, plain, "the height change is animated")

        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        store.setAgentIndicator(AgentIndicator(status: .completed), forSession: session.id)
        coordinator.reconcile()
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

    private func endRename(_ field: NSTextField) throws {
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.string = field.stringValue
        XCTAssertTrue(field.window?.makeFirstResponder(nil) == true)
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

    private static let narrowSidebar: CGFloat = 240

    /// Drives the width the way a divider drag does: the column tracks the outline, and the row views retile
    /// off that. Without it the column keeps its default width.
    private func setSidebarWidth(_ width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 400))
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        outline.frame = NSRect(x: 0, y: 0, width: width, height: outline.frame.height)
        outline.sizeLastColumnToFit()
        outline.layoutSubtreeIfNeeded()
    }
}
