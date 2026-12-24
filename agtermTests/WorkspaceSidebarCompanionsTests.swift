import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class WorkspaceSidebarCompanionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var window: NSWindow!
    private var outline: RecordingOutlineView!
    private var coordinator: WorkspaceSidebar.Coordinator!
    private var savedUserKeyEquivalents = true

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            savedUserKeyEquivalents = NSMenuItem.usesUserKeyEquivalents
            NSMenuItem.usesUserKeyEquivalents = false
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-companions-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            NSMenuItem.usesUserKeyEquivalents = savedUserKeyEquivalents
            GhosttyApp.shared.setFlaggedViewLayout(.flat)
            GhosttyApp.shared.setAgentStatusColors(activeHex: nil, blockedHex: nil, completedHex: nil)
            window?.orderOut(nil)
            window = nil
            outline = nil
            coordinator = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testAClickLeavesRevealedGroupsOpenUntilADoubleClickCannotFollow() throws {
        let group = try seed()
        let store = group.store
        let late = store.addWorkspace(name: "late")
        XCTAssertNotNil(store.addSession(toWorkspace: late.id, cwd: "/tmp"))
        let other = store.addWorkspace(name: "other")
        let clicked = try XCTUnwrap(store.addSession(toWorkspace: other.id, cwd: "/tmp"))
        store.setWorkspaceExpanded(group.work.id, expanded: false)
        store.setWorkspaceExpanded(late.id, expanded: false)
        store.selectSession(group.after.id)
        buildSidebar(for: store)
        coordinator.syncSelection()
        let work = try node(group.work.id)
        func click(_ id: UUID) throws {
            let before = try row(id)
            outline.selectRowIndexes(IndexSet(integer: before), byExtendingSelection: false)
            coordinator.syncSelection()
            XCTAssertEqual(store.selectedSessionID, id)
            XCTAssertEqual(try row(id), before)
        }
        func clickName(of id: UUID) throws -> DispatchWorkItem {
            let clickedRow = try row(id)
            let rect = outline.rect(ofRow: clickedRow)
            try aimClick(at: NSPoint(x: rect.midX, y: rect.midY), row: clickedRow)
            coordinator.handleSingleClick(outline)
            return try XCTUnwrap(coordinator.pendingRowToggle)
        }
        func isSavedOpen(_ id: UUID) -> Bool { store.workspaces.contains { $0.id == id && $0.isExpanded } }

        try click(clicked.id)
        coordinator.suppressExpansionPersist = true
        outline.expandItem(try node(late.id))
        coordinator.suppressExpansionPersist = false
        try XCTUnwrap(coordinator.foldBack.pending).perform()
        XCTAssertTrue(outline.isItemExpanded(work))
        coordinator.foldBack.clickedAt = -.infinity
        coordinator.foldBack.mouseButtonsDown = { true }
        try XCTUnwrap(coordinator.foldBack.pending).perform()
        XCTAssertTrue(outline.isItemExpanded(work))
        coordinator.foldBack.mouseButtonsDown = { false }
        try XCTUnwrap(coordinator.foldBack.pending).perform()
        XCTAssertFalse(outline.isItemExpanded(work))
        XCTAssertTrue(outline.isItemExpanded(try node(late.id)))

        store.selectSession(group.after.id)
        coordinator.syncSelection()
        XCTAssertFalse(outline.isItemExpanded(try node(late.id)))
        try click(clicked.id)
        let close = try clickName(of: group.work.id)
        coordinator.foldBack.clickedAt = -.infinity
        try XCTUnwrap(coordinator.foldBack.pending).perform()
        XCTAssertTrue(outline.isItemExpanded(work))
        close.perform()
        XCTAssertFalse(outline.isItemExpanded(work))
        XCTAssertFalse(isSavedOpen(group.work.id))

        let open = try clickName(of: group.work.id)
        coordinator.foldBack.clickedAt = -.infinity
        store.selectSession(group.after.id)
        coordinator.syncSelection()
        open.perform()
        XCTAssertTrue(isSavedOpen(group.work.id))

        store.setWorkspaceExpanded(group.work.id, expanded: false)
        coordinator.collapseOthers()
        XCTAssertTrue(outline.isItemExpanded(work))
        XCTAssertFalse(isSavedOpen(group.work.id))

        coordinator.foldBack.clickedAt = -.infinity
        store.selectSession(clicked.id)
        coordinator.syncSelection()
        _ = try clickName(of: late.id)
        let both = try clickName(of: group.work.id)
        coordinator.foldBack.clickedAt = -.infinity
        both.perform()
        XCTAssertTrue(isSavedOpen(late.id))
        XCTAssertTrue(isSavedOpen(group.work.id))
    }

    func testClicksNeverFoldOrOpenAWorkspaceWithoutSessions() throws {
        let store = try XCTUnwrap(library.activeStore)
        for expanded in [true, false] {
            let empty = store.addWorkspace(name: "empty")
            store.setWorkspaceExpanded(empty.id, expanded: expanded)
            buildSidebar(for: store)
            let row = try self.row(empty.id)
            outline.layoutSubtreeIfNeeded()
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
            cell.layoutSubtreeIfNeeded()
            let icon = try XCTUnwrap(cell.imageView)
            let iconFrame = icon.convert(icon.bounds, to: outline)
            let rect = outline.rect(ofRow: row)

            try aimClick(at: NSPoint(x: rect.midX, y: rect.midY), row: row)
            coordinator.handleSingleClick(outline)
            XCTAssertNil(coordinator.pendingRowToggle)
            try aimClick(at: NSPoint(x: iconFrame.midX, y: iconFrame.midY), row: row)
            coordinator.handleSingleClick(outline)
            XCTAssertEqual(store.workspaces.first { $0.id == empty.id }?.isExpanded, expanded)
            coordinator.handleDoubleClick(outline)
            XCTAssertEqual(store.workspaces.first { $0.id == empty.id }?.isExpanded, expanded)
            XCTAssertFalse(coordinator.renameController.isRenameInFlight)
            window.orderOut(nil)
        }
    }

    func testFoldingAParentKeepsTheActiveCompanion() throws {
        let group = try seed()
        buildSidebar(for: group.store)
        group.store.selectSession(group.first.id)
        coordinator.syncSelection()

        outline.collapseItem(try node(group.parent.id))

        XCTAssertEqual(group.store.selectedSessionID, group.first.id)
    }

    func testVisibleStepsFollowRevealsOnlyWhileTheSidebarIsShown() throws {
        let group = try seed()
        let store = group.store
        let folded = store.addWorkspace(name: "folded")
        let hidden = try XCTUnwrap(store.addSession(toWorkspace: folded.id, cwd: "/tmp"))
        let initial = try XCTUnwrap(store.navigableSessions.first)
        buildSidebar(for: store)
        store.selectSession(group.first.id)
        coordinator.syncSelection()
        let parent = try node(group.parent.id)
        let workspace = try node(folded.id)
        outline.collapseItem(parent)
        outline.collapseItem(workspace)

        func step(_ action: Action, to expected: Session, line: UInt = #line) {
            actions.dispatch(action)
            coordinator.syncSelection()
            XCTAssertEqual(store.selectedSessionID, expected.id, line: line)
        }

        step(.nextVisibleSession, to: group.after)
        XCTAssertFalse(outline.isItemExpanded(parent))
        step(.nextVisibleSession, to: initial)
        XCTAssertFalse(outline.isItemExpanded(workspace))
        step(.previousVisibleSession, to: group.after)

        step(.nextSession, to: hidden)
        XCTAssertTrue(outline.isItemExpanded(workspace))
        step(.nextVisibleSession, to: initial)
        XCTAssertFalse(outline.isItemExpanded(workspace))
        step(.previousVisibleSession, to: group.after)
        step(.previousSession, to: group.second)
        XCTAssertTrue(outline.isItemExpanded(parent))
        step(.previousVisibleSession, to: group.first)
        XCTAssertTrue(outline.isItemExpanded(parent))
        step(.previousSession, to: group.parent)
        XCTAssertFalse(outline.isItemExpanded(parent))

        store.setSidebarVisible(false)
        coordinator = nil
        outline = nil
        window = nil
        store.selectSession(initial.id)
        actions.dispatch(.previousVisibleSession)
        XCTAssertEqual(store.selectedSessionID, group.after.id)
        actions.dispatch(.previousVisibleSession)
        XCTAssertEqual(store.selectedSessionID, group.parent.id)
        store.selectSession(initial.id)
        store.setSidebarVisible(true)
        buildSidebar(for: store)
        XCTAssertFalse(outline.isItemExpanded(try node(folded.id)))
        XCTAssertFalse(outline.isItemExpanded(try node(group.parent.id)))
    }

    func testANoRevealSelectKeepsTheFoldedParentFoldedUntilAPlainSelect() throws {
        let group = try seed()
        buildSidebar(for: group.store)
        group.store.selectSession(group.after.id)
        coordinator.syncSelection()
        let parent = try node(group.parent.id)
        outline.collapseItem(parent)

        group.store.openSession(group.first.id, reveals: false)
        coordinator.syncSelection()
        coordinator.syncSelection()

        XCTAssertEqual(group.store.selectedSessionID, group.first.id)
        XCTAssertFalse(outline.isItemExpanded(parent))
        XCTAssertTrue(outline.selectedRowIndexes.isEmpty)
        outline.expandItem(parent)
        XCTAssertEqual(outline.selectedRowIndexes, IndexSet(integer: try row(group.first.id)))
        outline.collapseItem(parent)

        group.store.openSession(group.first.id)
        coordinator.syncSelection()

        XCTAssertTrue(outline.isItemExpanded(parent))
        XCTAssertEqual(outline.selectedRowIndexes, IndexSet(integer: try row(group.first.id)))

        outline.collapseItem(parent)
        group.store.openSession(group.first.id, reveals: false)
        coordinator.syncSelection()
        XCTAssertFalse(outline.isItemExpanded(parent))

        group.store.openSession(group.first.id)
        coordinator.syncSelection()
        XCTAssertTrue(outline.isItemExpanded(parent))
    }

    func testSessionsDragNestAndUnnestInBatchesAndAMixedSelectionIsRefused() throws {
        let group = try seed()
        let resident = try group.store.addCompanion(to: group.after.id, options: CompanionOptions(name: "resident")).get()
        let other = try XCTUnwrap(group.store.addSession(toWorkspace: group.work.id, cwd: "/tmp", name: "other"))
        let extra = try XCTUnwrap(group.store.addSession(toWorkspace: group.work.id, cwd: "/tmp", name: "extra"))
        let host = try XCTUnwrap(group.store.addSession(toWorkspace: group.work.id, cwd: "/tmp", name: "host"))
        let guest = try group.store.addCompanion(to: host.id, options: CompanionOptions(name: "guest")).get()
        let dest = try XCTUnwrap(group.store.addSession(toWorkspace: group.work.id, cwd: "/tmp", name: "dest"))
        buildSidebar(for: group.store)
        let before = group.store.workspaces.first { $0.id == group.work.id }?.sessions.map(\.id)

        XCTAssertFalse(try drop([group.parent.id, group.first.id], onRow: group.after.id))
        XCTAssertEqual(group.store.workspaces.first { $0.id == group.work.id }?.sessions.map(\.id), before)

        XCTAssertTrue(try drop([group.parent.id], onRow: group.after.id))

        XCTAssertEqual(group.store.companions(of: group.after.id).map(\.id),
                       [group.parent.id, group.first.id, group.second.id, resident.id])
        for moved in [group.parent, group.first, group.second] {
            XCTAssertEqual(moved.parentID, group.after.id)
            XCTAssertTrue(group.store.session(withID: moved.id) === moved)
        }

        XCTAssertTrue(try drop([other.id, extra.id], onRow: group.after.id))
        XCTAssertEqual([other.parentID, extra.parentID], [group.after.id, group.after.id])

        XCTAssertTrue(try drop([resident.id, guest.id], onRow: dest.id))
        XCTAssertEqual([resident.parentID, guest.parentID], [dest.id, dest.id])

        XCTAssertTrue(try drop([resident.id, guest.id], onto: group.work.id, childIndex: 0))
        XCTAssertEqual([resident.parentID, guest.parentID], [nil, nil])
    }

    private func drop(_ ids: [UUID], onRow target: UUID) throws -> Bool {
        try drop(ids, onto: target)
    }

    private func drop(_ ids: [UUID], onto target: UUID, childIndex: Int = SidebarDrop.onItemIndex) throws -> Bool {
        try drop(ids, item: try node(target), childIndex: childIndex)
    }

    private func drop(_ ids: [UUID], item: SidebarNode?, childIndex: Int) throws -> Bool {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("agterm-companions-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(ids.map(\.uuidString).joined(separator: "\n"), forType: sessionPasteboardType)
        let info = SidebarDrag(pasteboard, over: outline)
        let operation = coordinator.outlineView(outline, validateDrop: info, proposedItem: item, proposedChildIndex: childIndex)
        guard operation == .move else { return false }
        return coordinator.outlineView(outline, acceptDrop: info, item: outline.dropItem,
                                       childIndex: outline.dropChildIndex)
    }

    private func seed() throws -> CompanionRows {
        let store = try XCTUnwrap(library.activeStore)
        let work = store.addWorkspace(name: "work")
        let parent = try XCTUnwrap(store.addSession(toWorkspace: work.id, cwd: "/tmp", name: "parent"))
        let after = try XCTUnwrap(store.addSession(toWorkspace: work.id, cwd: "/tmp", name: "after"))
        let first = try store.addCompanion(to: parent.id, options: CompanionOptions(name: "first")).get()
        let second = try store.addCompanion(to: parent.id, options: CompanionOptions(name: "second")).get()
        return CompanionRows(store: store, work: work, parent: parent, first: first, second: second, after: after)
    }

    /// aimClick makes a mouse-up the app's current event and hands its point to the outline: on CI's macOS 26 a posted
    /// event came back from the queue 276 points off.
    private func aimClick(at point: NSPoint, row: Int) throws {
        let event = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        NSApp.postEvent(event, atStart: true)
        XCTAssertNotNil(NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true))
        outline.fakeClickedRow = row
        outline.fakeClickPoint = point
    }

    private func node(_ id: UUID) throws -> SidebarNode {
        try XCTUnwrap(outline.item(atRow: try row(id)) as? SidebarNode)
    }

    private func row(_ id: UUID) throws -> Int {
        try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id },
                      "no visible row for \(id)")
    }

    private func buildSidebar(for store: AppStore) {
        outline = RecordingOutlineView()
        coordinator = WorkspaceSidebar.Coordinator(store: store, actions: actions)
        coordinator.foldBack.mouseButtonsDown = { false }
        outline.dataSource = coordinator
        outline.delegate = coordinator
        outline.headerView = nil
        outline.rowSizeStyle = .custom
        outline.rowHeight = AppSettings.sidebarRowHeight(fontSize: GhosttyApp.shared.sidebarFontSize)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 400))
        scroll.documentView = outline
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll

        coordinator.outlineView = outline
        coordinator.renameController.outlineView = outline
        coordinator.seedExpansionFromModel()
        coordinator.rebuildAndReload()
    }
}

private struct CompanionRows {
    let store: AppStore
    let work: Workspace
    let parent: Session
    let first: Session
    let second: Session
    let after: Session
}

final class RecordingOutlineView: NSOutlineView {
    var fakeClickedRow: Int?
    override var clickedRow: Int { fakeClickedRow ?? super.clickedRow }
    var fakeClickPoint: NSPoint?
    override func convert(_ point: NSPoint, from view: NSView?) -> NSPoint {
        if view == nil, let fakeClickPoint { return fakeClickPoint }
        return super.convert(point, from: view)
    }
    private(set) var dropItem: Any?
    private(set) var dropChildIndex = SidebarDrop.onItemIndex

    override func setDropItem(_ item: Any?, dropChildIndex index: Int) {
        dropItem = item
        dropChildIndex = index
        super.setDropItem(item, dropChildIndex: index)
    }
}

@MainActor
final class SidebarDrag: NSObject, @preconcurrency NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingDestinationWindow: NSWindow?
    let draggingLocation: NSPoint

    init(_ pasteboard: NSPasteboard, over view: NSView, at location: NSPoint = .zero) {
        draggingPasteboard = pasteboard
        draggingDestinationWindow = view.window
        draggingLocation = location
    }

    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to _: NSPoint) {}
    func enumerateDraggingItems(options _: NSDraggingItemEnumerationOptions = [], for _: NSView?, classes _: [AnyClass],
                                searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
