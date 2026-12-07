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

    func testWorkspaceRowStartsWhereTheDisclosureTriangleEnds() throws {
        try XCTSkipUnless(trimApplies)
        try buildSidebar()

        let row = try workspaceRow()
        XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: row).minX, outline.frameOfOutlineCell(atRow: row).maxX,
                       "a row icon stranded past the triangle is the gap this trim exists to close")
    }

    func testRowIconClearsTheTriangleByTheCellInset() throws {
        try XCTSkipUnless(trimApplies)
        try buildSidebar()

        let row = try workspaceRow()
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
        cell.layoutSubtreeIfNeeded()
        let icon = try XCTUnwrap(cell.imageView)
        XCTAssertEqual(icon.convert(icon.bounds, to: outline).minX, outline.frameOfOutlineCell(atRow: row).maxX + 2,
                       "the gap after the triangle should match the inset before it")
    }

    func testFlatLeafRowStartsWhereAParentRowDoes() throws {
        try XCTSkipUnless(trimApplies)
        let pair = buildPair()

        XCTAssertEqual(pair.trimmed.frameOfCell(atColumn: 0, row: StubOutlineData.leafRow).minX,
                       pair.trimmed.frameOfCell(atColumn: 0, row: StubOutlineData.parentRow).minX,
                       "flagged mode is all level-0 leaves, and they must not be left behind at the old offset")
    }

    func testSessionRowKeepsItsPerLevelIndent() throws {
        try buildSidebar()

        let workspace = outline.frameOfCell(atColumn: 0, row: try workspaceRow())
        let session = outline.frameOfCell(atColumn: 0, row: try sessionRow())
        XCTAssertEqual(session.minX - workspace.minX, Self.indentationPerLevel,
                       "the trim is the same at every level, so the outline's own indent has to survive it")
    }

    func testTrimLeavesTheTrailingEdgeAlone() {
        let pair = buildPair()

        for row in 0..<pair.plain.numberOfRows {
            XCTAssertEqual(pair.trimmed.frameOfCell(atColumn: 0, row: row).maxX,
                           pair.plain.frameOfCell(atColumn: 0, row: row).maxX,
                           "the status glyph and badge hang off the trailing edge and must not move")
        }
    }

    func testBelowTheGateFramesMatchAPlainOutline() throws {
        try XCTSkipIf(trimApplies)
        let pair = buildPair()

        for row in 0..<pair.plain.numberOfRows {
            XCTAssertEqual(pair.trimmed.frameOfCell(atColumn: 0, row: row),
                           pair.plain.frameOfCell(atColumn: 0, row: row),
                           "an earlier macOS lays the row out tightly already, and the override promises to keep that")
        }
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

    private var trimApplies: Bool {
        if #available(macOS 27.0, *) { return true }
        return false
    }

    private func workspaceRow() throws -> Int {
        try row(ofKind: .workspace)
    }

    func testACompanionRowIndentsOneLevelPastItsParent() throws {
        let store = try XCTUnwrap(library.activeStore)
        let parent = try XCTUnwrap(store.activeSession)
        let companion = try store.addCompanion(to: parent.id).get()
        try buildSidebar()

        let parentFrame = outline.frameOfCell(atColumn: 0, row: try row(of: parent.id))
        let companionFrame = outline.frameOfCell(atColumn: 0, row: try row(of: companion.id))
        XCTAssertEqual(companionFrame.minX - parentFrame.minX, Self.indentationPerLevel)
        XCTAssertEqual(companionFrame.maxX, parentFrame.maxX)
    }

    // a companion nested after the build widened the outline column past the sidebar, clipping every glyph
    func testACompanionAddedLaterKeepsStatusAndBadgeInsideTheSidebar() throws {
        let store = try XCTUnwrap(library.activeStore)
        let parent = try XCTUnwrap(store.activeSession)
        let workspaceID = try XCTUnwrap(store.currentWorkspaceID)
        let other = try XCTUnwrap(store.addSession(toWorkspace: workspaceID, cwd: NSTemporaryDirectory(), select: false))
        try buildSidebar()
        let companion = try store.addCompanion(to: parent.id).get()
        for session in [parent, other, companion] {
            session.agentIndicator = AgentIndicator(status: .blocked)
            session.unseenCount = 3
        }
        coordinator.reconcile()

        let clip = scroll.contentView
        for session in [parent, other, companion] {
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: try row(of: session.id), makeIfNecessary: true) as? SidebarCellView)
            cell.layoutSubtreeIfNeeded()
            for view in [cell.statusIcon, cell.badge] as [NSView] {
                XCTAssertGreaterThan(view.bounds.width, 0, "\(session.displayName): \(type(of: view)) is not shown")
                XCTAssertLessThanOrEqual(view.convert(view.bounds, to: clip).maxX, clip.bounds.maxX,
                                         "\(session.displayName): \(type(of: view)) runs past the sidebar edge")
            }
        }
    }

    func testHiddenChevronsStartWorkspaceRowsAtTheEdgeOnEveryVersion() throws {
        GhosttyApp.shared.setHiddenInterfaceElements([.workspaceChevrons])
        try buildSidebar()

        let workspace = try workspaceRow()
        XCTAssertEqual(outline.frameOfOutlineCell(atRow: workspace), .zero)
        XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: workspace).minX, 0)
        XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: try sessionRow()).minX, Self.indentationPerLevel)
    }

    // hiding the triangle through shouldShowOutlineCellForItem made AppKit ignore collapseItem for that row
    func testHiddenChevronsLeaveTheWorkspaceFoldable() throws {
        GhosttyApp.shared.setHiddenInterfaceElements([.workspaceChevrons])
        try buildSidebar()

        let node = try XCTUnwrap(outline.item(atRow: try workspaceRow()))
        outline.collapseItem(node)

        XCTAssertFalse(outline.isItemExpanded(node))
    }

    func testHiddenChevronsKeepACompanionParentsTriangleWholeAheadOfItsContent() throws {
        let store = try XCTUnwrap(library.activeStore)
        let parent = try XCTUnwrap(store.activeSession)
        _ = try store.addCompanion(to: parent.id).get()
        try buildSidebar()
        let nativeWidth = outline.frameOfOutlineCell(atRow: try row(of: parent.id)).width
        XCTAssertGreaterThan(nativeWidth, 0)
        GhosttyApp.shared.setHiddenInterfaceElements([.workspaceChevrons])

        for density in [SidebarDensity.standard, .compact] {
            GhosttyApp.shared.setSidebarDensity(density)
            postAppearanceChange()
            let row = try row(of: parent.id)
            let triangle = outline.frameOfOutlineCell(atRow: row)
            XCTAssertEqual(triangle.width, nativeWidth, "\(density)")
            XCTAssertGreaterThanOrEqual(triangle.minX, 0, "\(density)")
            XCTAssertEqual(triangle.maxX, outline.frameOfCell(atColumn: 0, row: row).minX, "\(density)")
        }
    }

    func testHiddenChevronsKeepARootParentsTriangleWholeAheadOfItsContent() throws {
        let store = try XCTUnwrap(library.activeStore)
        let root = try XCTUnwrap(store.rootWorkspace)
        let parent = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        let companion = try store.addCompanion(to: parent.id).get()
        try buildSidebar()
        let nativeWidth = outline.frameOfOutlineCell(atRow: try row(of: parent.id)).width
        XCTAssertGreaterThan(nativeWidth, 0)
        GhosttyApp.shared.setHiddenInterfaceElements([.workspaceChevrons])

        for density in [SidebarDensity.standard, .compact] {
            GhosttyApp.shared.setSidebarDensity(density)
            postAppearanceChange()
            let row = try row(of: parent.id)
            let triangle = outline.frameOfOutlineCell(atRow: row)
            let content = outline.frameOfCell(atColumn: 0, row: row).minX
            XCTAssertEqual(triangle.width, nativeWidth, "\(density)")
            XCTAssertGreaterThanOrEqual(triangle.minX, 0, "\(density)")
            XCTAssertEqual(triangle.maxX, content, "\(density)")
            XCTAssertGreaterThan(outline.frameOfCell(atColumn: 0, row: try self.row(of: companion.id)).minX, content, "\(density)")
        }
    }

    func testATopLevelParentsPillSpansTheChevronStripSoItsTriangleSitsInside() throws {
        let store = try XCTUnwrap(library.activeStore)
        let inWorkspace = try XCTUnwrap(store.activeSession)
        let root = try XCTUnwrap(store.rootWorkspace)
        let parent = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        _ = try store.addCompanion(to: parent.id).get()
        try buildSidebar()

        for density in [SidebarDensity.standard, .compact] {
            GhosttyApp.shared.setSidebarDensity(density)
            postAppearanceChange()
            let rootRow = try row(of: parent.id)
            let triangle = outline.frameOfOutlineCell(atRow: rootRow)
            let pill = try pillAndIcon(of: parent.id).pill
            XCTAssertGreaterThan(triangle.width, 0, "\(density)")
            XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: rootRow).minX,
                           outline.frameOfCell(atColumn: 0, row: try workspaceRow()).minX, "\(density)")
            XCTAssertGreaterThanOrEqual(triangle.minX, pill.minX, "\(density)")
            XCTAssertLessThanOrEqual(triangle.maxX, pill.maxX, "\(density)")
            XCTAssertEqual(try pillAndIcon(of: inWorkspace.id).pill.minX, 8, "\(density)")
        }
    }

    func testATopLevelLeafLinesUpWithTheWorkspaceRowsFirstGlyphUntilASiblingHoldsCompanions() throws {
        let store = try XCTUnwrap(library.activeStore)
        let root = try XCTUnwrap(store.rootWorkspace)
        let leaf = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        let parent = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        try buildSidebar()
        let hiddenSets: [Set<InterfaceElement>] = [[], [.workspaceIcons], [.workspaceChevrons], [.workspaceIcons, .workspaceChevrons]]

        for density in [SidebarDensity.standard, .compact] {
            GhosttyApp.shared.setSidebarDensity(density)
            for hidden in hiddenSets {
                GhosttyApp.shared.setHiddenInterfaceElements(hidden)
                postAppearanceChange()
                let label = "\(density) \(hidden.map(\.rawValue).sorted())"
                let workspace = try workspaceRow()
                let workspaceCell = try cellParts(atRow: workspace)
                let triangle = outline.frameOfOutlineCell(atRow: workspace)
                let firstGlyph = hidden.contains(.workspaceIcons)
                    ? (hidden.contains(.workspaceChevrons) ? workspaceCell.name.minX + 2 : triangle.minX)
                    : workspaceCell.icon.minX
                XCTAssertEqual(try cellParts(atRow: try row(of: leaf.id)).icon.minX, firstGlyph, label)

                let companion = try store.addCompanion(to: parent.id).get()
                coordinator.reconcile()
                let parentRow = try row(of: parent.id)
                XCTAssertEqual(try cellParts(atRow: try row(of: leaf.id)).icon.minX, try cellParts(atRow: parentRow).icon.minX, label)
                let parentTriangle = outline.frameOfOutlineCell(atRow: parentRow)
                XCTAssertGreaterThan(parentTriangle.width, 0, label)
                XCTAssertGreaterThanOrEqual(parentTriangle.minX, 0, label)
                XCTAssertLessThanOrEqual(parentTriangle.maxX, outline.frameOfCell(atColumn: 0, row: parentRow).minX, label)

                _ = store.closeSession(companion.id)
                coordinator.reconcile()
                XCTAssertEqual(try cellParts(atRow: try row(of: leaf.id)).icon.minX, firstGlyph, label)
            }
        }
    }

    func testRowsWhoseFirstGlyphSitsAtTheEdgeStartTheirPillInTheMargin() throws {
        let store = try XCTUnwrap(library.activeStore)
        let nested = try XCTUnwrap(store.activeSession)
        _ = try store.addCompanion(to: nested.id).get()
        let root = try XCTUnwrap(store.rootWorkspace)
        let leaf = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        let parent = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        _ = try store.addCompanion(to: parent.id).get()
        try buildSidebar()
        let hiddenSets: [Set<InterfaceElement>] = [[], [.workspaceIcons], [.workspaceChevrons], [.workspaceIcons, .workspaceChevrons]]

        for density in [SidebarDensity.standard, .compact] {
            GhosttyApp.shared.setSidebarDensity(density)
            for hidden in hiddenSets {
                GhosttyApp.shared.setHiddenInterfaceElements(hidden)
                postAppearanceChange()
                let label = "\(density) \(hidden.map(\.rawValue).sorted())"
                let topEdge: CGFloat = hidden.isEmpty ? 0 : -4
                let leafPill = try pillAndIcon(of: leaf.id)
                XCTAssertEqual(leafPill.pill.minX, topEdge, label)
                let parentPill = try pillAndIcon(of: parent.id).pill
                XCTAssertEqual(parentPill.minX, topEdge, label)
                let nestedPill = try pillAndIcon(of: nested.id).pill
                XCTAssertEqual(nestedPill.minX, hidden.contains(.workspaceChevrons) ? -4 : 8, label)
                XCTAssertEqual(Set([leafPill.pill.maxX, parentPill.maxX, nestedPill.maxX]).count, 1, label)

                let parentRow = try row(of: parent.id)
                let parentTriangle = outline.frameOfOutlineCell(atRow: parentRow)
                let parentButton = try disclosureButtonFrame(atRow: parentRow)
                XCTAssertEqual(parentButton.minX, parentTriangle.minX, label)
                XCTAssertGreaterThanOrEqual(parentButton.minX, parentPill.minX, label)
                let nestedRow = try row(of: nested.id)
                let nestedTriangle = outline.frameOfOutlineCell(atRow: nestedRow)
                let nestedButton = try disclosureButtonFrame(atRow: nestedRow)
                XCTAssertEqual(nestedButton.minX, nestedTriangle.minX, label)
                XCTAssertGreaterThanOrEqual(nestedButton.minX, nestedPill.minX, label)
                guard trimApplies else { continue }
                XCTAssertEqual(parentButton, parentTriangle, label)
                XCTAssertEqual(nestedButton, nestedTriangle, label)
                guard !hidden.isEmpty else { continue }
                XCTAssertGreaterThanOrEqual(leafPill.icon.minX - leafPill.pill.minX, 6, label)
                XCTAssertGreaterThanOrEqual(parentTriangle.minX - parentPill.minX, 6, label)
            }
        }
    }

    func testAPillHangingPastTheRowEdgeIsDrawnByAnUnclippedLayerOnlyWhileSelected() throws {
        let store = try XCTUnwrap(library.activeStore)
        let root = try XCTUnwrap(store.rootWorkspace)
        let leaf = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp", select: false))
        try buildSidebar()
        GhosttyApp.shared.setHiddenInterfaceElements([.workspaceIcons])
        postAppearanceChange()
        let leafRow = try row(of: leaf.id)
        let rowView = try XCTUnwrap(outline.rowView(atRow: leafRow, makeIfNecessary: true) as? SidebarRowView)
        let pillLayer = { rowView.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first }

        outline.selectRowIndexes([leafRow], byExtendingSelection: false)
        rowView.displayIfNeeded()
        let shown = try XCTUnwrap(pillLayer())
        XCTAssertFalse(shown.isHidden)
        XCTAssertEqual(shown.path?.boundingBox, rowView.selectionRect)
        XCTAssertLessThan(rowView.selectionRect.minX, 0)
        XCTAssertFalse(rowView.clipsToBounds)
        XCTAssertFalse(rowView.layer?.masksToBounds ?? true)
        XCTAssertFalse(outline.clipsToBounds)

        rowView.isTargetForDropOperation = true
        rowView.displayIfNeeded()
        XCTAssertTrue(shown.isHidden)
        rowView.isTargetForDropOperation = false
        rowView.displayIfNeeded()
        XCTAssertFalse(shown.isHidden)

        outline.deselectAll(nil)
        rowView.displayIfNeeded()
        XCTAssertTrue(try XCTUnwrap(pillLayer()).isHidden)
    }

    func testTogglingChevronsOnAMountedSidebarReappliesTheLayoutBothWays() throws {
        try buildSidebar()
        postAppearanceChange()
        let shown = try layoutSnapshot()
        XCTAssertNotEqual(shown.triangle, .zero)
        XCTAssertEqual(scroll.contentInsets.left, 8)

        GhosttyApp.shared.setHiddenInterfaceElements([.workspaceChevrons])
        postAppearanceChange()
        XCTAssertEqual(outline.frameOfOutlineCell(atRow: try workspaceRow()), .zero)
        XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: try workspaceRow()).minX, 0)
        XCTAssertEqual(scroll.contentInsets.left, 6)

        GhosttyApp.shared.setHiddenInterfaceElements([])
        postAppearanceChange()
        XCTAssertEqual(try layoutSnapshot(), shown)
        XCTAssertEqual(scroll.contentInsets.left, 8)
    }

    func testFlatAndPlainFlaggedRowsDropTheStripWithChevronsShown() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        store.setFlag(true, forSession: session.id)
        try buildSidebar()
        let tree = try layoutSnapshot()

        for layout in [FlaggedViewLayout.flat, .plain] {
            GhosttyApp.shared.setFlaggedViewLayout(layout)
            store.setSidebarMode(.flagged)
            coordinator.reconcile()
            XCTAssertEqual(outline.frameOfCell(atColumn: 0, row: try row(of: session.id)).minX, 6, "\(layout)")
            XCTAssertEqual(scroll.contentInsets.left, 6, "\(layout): the margin follows the dropped strip, not the setting")

            store.setSidebarMode(.tree)
            coordinator.reconcile()
            XCTAssertEqual(try layoutSnapshot(), tree, "\(layout): the ordinary tree keeps its strip")
            XCTAssertEqual(scroll.contentInsets.left, 8, "\(layout)")
        }
    }

    // the flat list moved its rows to the edge while the pill kept its 8pt inset, leaving the icon outside it
    func testFlatAndPlainFlaggedPillsHoldTheRowIcon() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        store.setFlag(true, forSession: session.id)
        try buildSidebar()
        let tree = try pillAndIcon(of: session.id)

        for density in [SidebarDensity.standard, .compact] {
            GhosttyApp.shared.setSidebarDensity(density)
            for layout in [FlaggedViewLayout.flat, .plain] {
                GhosttyApp.shared.setFlaggedViewLayout(layout)
                store.setSidebarMode(.flagged)
                coordinator.reconcile()
                postAppearanceChange()
                let flat = try pillAndIcon(of: session.id)
                XCTAssertEqual(flat.pill.minX, 0, "\(density) \(layout)")
                XCTAssertEqual(flat.icon.minX - flat.pill.minX, 8, "\(density) \(layout)")

                store.setSidebarMode(.tree)
                coordinator.reconcile()
                XCTAssertEqual(try pillAndIcon(of: session.id).pill.minX, 8, "\(density) \(layout)")
            }
        }
        GhosttyApp.shared.setSidebarDensity(.standard)
        postAppearanceChange()
        XCTAssertEqual(try pillAndIcon(of: session.id).pill, tree.pill)
    }

    private func pillAndIcon(of id: UUID) throws -> (pill: NSRect, icon: NSRect) {
        let row = try row(of: id)
        let rowView = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: true) as? SidebarRowView)
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
        cell.layoutSubtreeIfNeeded()
        let icon = try XCTUnwrap(cell.imageView)
        return (rowView.convert(rowView.selectionRect, to: outline), icon.convert(icon.bounds, to: outline))
    }

    private func disclosureButtonFrame(atRow row: Int) throws -> NSRect {
        let rowView = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: true))
        rowView.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(rowView.subviews.first { $0.identifier == NSOutlineView.disclosureButtonIdentifier })
        return button.convert(button.bounds, to: outline)
    }

    private func cellParts(atRow row: Int) throws -> (icon: NSRect, name: NSRect) {
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? SidebarCellView)
        cell.layoutSubtreeIfNeeded()
        let icon = try XCTUnwrap(cell.imageView)
        let name = try XCTUnwrap(cell.textField)
        return (icon.convert(icon.bounds, to: outline), name.convert(name.bounds, to: outline))
    }

    private struct LayoutSnapshot: Equatable {
        let triangle: NSRect
        let workspace: NSRect
        let session: NSRect
    }

    private func layoutSnapshot() throws -> LayoutSnapshot {
        let workspace = try workspaceRow()
        return LayoutSnapshot(triangle: outline.frameOfOutlineCell(atRow: workspace),
                              workspace: outline.frameOfCell(atColumn: 0, row: workspace),
                              session: outline.frameOfCell(atColumn: 0, row: try sessionRow()))
    }

    private func postAppearanceChange() {
        NotificationCenter.default.post(name: .agtermAppearanceChanged, object: nil)
        outline.layoutSubtreeIfNeeded()
    }

    private func row(of id: UUID) throws -> Int {
        outline.layoutSubtreeIfNeeded()
        return try XCTUnwrap((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? SidebarNode)?.id == id })
    }

    private func sessionRow() throws -> Int {
        try row(ofKind: .session)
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

    /// The same rows in a `SidebarOutlineView` and a stock `NSOutlineView`, so AppKit's own layout is the
    /// oracle for what the override is supposed to leave alone.
    private func buildPair() -> (trimmed: SidebarOutlineView, plain: NSOutlineView) {
        let trimmed = SidebarOutlineView()
        let plain = NSOutlineView()
        pairWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.sidebarWidth * 2, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        pairWindow.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.sidebarWidth * 2, height: 400))
        pairWindow.contentView = container
        for (index, outline) in [trimmed, plain].enumerated() {
            outline.dataSource = stub
            container.addSubview(outline)
            outline.frame = NSRect(x: CGFloat(index) * Self.sidebarWidth, y: 0, width: Self.sidebarWidth, height: 400)
            configure(outline)
            outline.reloadData()
            outline.expandItem(nil, expandChildren: true)
            outline.sizeLastColumnToFit()
            outline.layoutSubtreeIfNeeded()
        }
        return (trimmed, plain)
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
