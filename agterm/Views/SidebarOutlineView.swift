import AppKit

/// `NSOutlineView` subclass routing the per-row context menu and double-click rename to the coordinator.
final class SidebarOutlineView: NSOutlineView {
    // never become first responder: focus lives in the terminal, and a mouse click still selects the row
    // (selection is independent of first responder). Otherwise the responder bounce (terminal → outline →
    // terminal, via mouseDown's focusActiveTerminal) makes AppKit re-set `isEmphasized` on the rows — an
    // extra repaint that flicks the selection pill on every click. Programmatic selection never bounces.
    override var acceptsFirstResponder: Bool { false }

    // expansion would widen the column per nesting level and push every row's trailing glyph and badge past the
    // sidebar edge; the column's autoresizing mask already fits it to the sidebar.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesOutlineColumn = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Where a row's content belongs: the level-0 disclosure triangle ends at 14pt, and the cell's own 2pt
    /// icon inset supplies the gap after it.
    private static let contentX: CGFloat = 14

    /// reservesDisclosureColumn is false with workspace chevrons hidden or in a flat flagged list. It stays true while
    /// every workspace is empty, so a first session never shifts the rows.
    var reservesDisclosureColumn = true

    /// listsSessionsFlat is true for the flat and plain flagged lists.
    var listsSessionsFlat = false

    /// alignsTopLevelLeaves is true while either workspace glyph is hidden: a top-level leaf then lines its icon up
    /// with the workspace row's first visible glyph, the chevron, the workspace icon or the name, on every version. With
    /// chevrons on it keeps the chevron column even while every workspace is empty, so a first session never shifts it.
    var alignsTopLevelLeaves = false

    /// selectionMinX is where a row's selection pill starts. A flat list has no strip to leave room for, and a
    /// top-level session's pill spans the strip, where its companions' triangle sits. It is negative for a row whose
    /// first glyph sits at the outline's edge, whose pill then hangs into the scroll view's left inset.
    func selectionMinX(atRow row: Int) -> CGFloat {
        if overhangsLeadingEdge(row) { return -Self.edgePillOverhang }
        if listsSessionsFlat { return 0 }
        guard reservesDisclosureColumn, row >= 0, level(forRow: row) == 0,
              (item(atRow: row) as? SidebarNode)?.kind == .session else { return 8 }
        return 0
    }

    // fits both scroll insets, 8 with the strip and 6 without
    private static let edgePillOverhang: CGFloat = 4

    // with the cell's 2pt icon inset, puts the icon 8pt inside a pill starting at 0, as in the tree
    private static let flatContentX: CGFloat = 6

    /// macOS 27 reserves a wider leading strip than the triangle occupies — a level-0 cell starts at 26
    /// against a triangle ending at 14 — leaving the row icon stranded mid-gap. Trim the surplus, computed
    /// from the frame rather than fixed so a release that lays out at `contentX` keeps its own geometry,
    /// and gated on the version because the earlier layout is already tight and cannot be tested here.
    /// Without the reserved strip, and for an aligned top-level leaf, the trim runs on every version.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var frame = super.frameOfCell(atColumn: column, row: row)
        guard !frame.isEmpty, tableColumns.indices.contains(column), tableColumns[column] === outlineTableColumn,
              let target = contentMinX(atRow: row) else { return frame }
        let trim = max(0, frame.minX - target)
        frame.origin.x -= trim
        frame.size.width += trim
        return frame
    }

    /// frameOfOutlineCell hides workspace triangles with an empty frame: all of them without the strip, and an empty
    /// workspace's always. `shouldShowOutlineCellForItem` would hide them too, but AppKit then refuses to collapse the item.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        if row >= 0, let node = item(atRow: row) as? SidebarNode, node.kind == .workspace, node.children.isEmpty { return .zero }
        var frame = super.frameOfOutlineCell(atRow: row)
        guard !reservesDisclosureColumn, !frame.isEmpty, let target = contentMinX(atRow: row) else { return frame }
        guard level(forRow: row) + rootBlockShift(atRow: row) > 0 else { return .zero }
        frame.origin.x = target - frame.width
        return frame
    }

    /// contentMinX returns nil to keep the native frame. Without the strip the shift stops short of a nested
    /// triangle's width, so a companion parent's still fits at compact's 10pt indent.
    private func contentMinX(atRow row: Int) -> CGFloat? {
        let level = level(forRow: row)
        guard level >= 0 else { return nil }
        let indent = CGFloat(level) * indentationPerLevel
        if listsSessionsFlat { return Self.flatContentX + indent }
        if isAlignedTopLevelLeaf(row) { return topLevelLeafMinX }
        guard reservesDisclosureColumn else {
            return striplessContentX + indent + CGFloat(rootBlockShift(atRow: row)) * indentationPerLevel
        }
        guard #available(macOS 27.0, *) else { return nil }
        return Self.contentX + indent
    }

    /// rootBlockShift is 1 for a row of the root block: without the strip a level-0 session parent has no room
    /// for its triangle, so the block starts one step in, where a workspace's own sessions start.
    private func rootBlockShift(atRow row: Int) -> Int {
        var top = item(atRow: row)
        while let up = parent(forItem: top) { top = up }
        return (top as? SidebarNode)?.kind == .session ? 1 : 0
    }

    private var striplessContentX: CGFloat { max(0, Self.contentX - indentationPerLevel) }

    // the leaf follows AppKit's native disclosure inset with the strip, the workspace row's content without it
    private var topLevelLeafMinX: CGFloat {
        guard reservesDisclosureColumn else { return striplessContentX }
        let row = triangleAnchor.map { self.row(forItem: $0) } ?? -1
        let triangle = row >= 0 ? super.frameOfOutlineCell(atRow: row) : .zero
        return triangle.isEmpty ? 0 : max(0, triangle.minX - SidebarCellView.iconInset)
    }

    /// triangleAnchor is the first expandable level-0 row, an empty workspace included, found once per reload rather than per frame.
    private weak var triangleAnchor: SidebarNode?

    override func reloadData() {
        super.reloadData()
        triangleAnchor = (0..<numberOfRows).lazy.filter { self.level(forRow: $0) == 0 }
            .compactMap { self.item(atRow: $0) as? SidebarNode }.first { self.isExpandable($0) }
    }

    /// layout sets each row's hover "+" from the pointer: moving or reloading a cell under a still pointer can miss
    /// its mouseEntered or mouseExited.
    override func layout() {
        super.layout()
        enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? SidebarCellView)?.updateAddButton()
        }
    }

    /// overhangsLeadingEdge is true for a top-level session while either workspace glyph is hidden, and for a
    /// companion parent without the strip, whose triangle then hangs at the outline's edge.
    private func overhangsLeadingEdge(_ row: Int) -> Bool {
        guard !listsSessionsFlat, row >= 0, let node = item(atRow: row) as? SidebarNode, node.kind == .session else {
            return false
        }
        if alignsTopLevelLeaves, level(forRow: row) == 0 { return true }
        return !reservesDisclosureColumn && isExpandable(node)
    }

    /// isAlignedTopLevelLeaf is false while a top-level session draws a triangle, whose icon then gives the column: a
    /// leaf under the chevron would read as that session's parent. The root block comes first, so such a session is
    /// the anchor.
    private func isAlignedTopLevelLeaf(_ row: Int) -> Bool {
        guard alignsTopLevelLeaves, triangleAnchor?.kind != .session, row >= 0, level(forRow: row) == 0,
              let node = item(atRow: row) as? SidebarNode, node.kind == .session else { return false }
        return !isExpandable(node)
    }

    /// One detached template, so AppKit's per-button observer leak (seen on macOS 27.0.1 and 27.2) hits it alone.
    private static var disclosureTemplate: NSButton?

    override func makeView(withIdentifier identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        guard #available(macOS 27.0, *), identifier == NSOutlineView.disclosureButtonIdentifier else {
            return super.makeView(withIdentifier: identifier, owner: owner)
        }
        // NSTableView's lookup only dequeues a button AppKit set aside; NSOutlineView's makes a new one when none is
        if let queued = dequeueFromTableView(identifier, owner: owner) { return queued }
        if Self.disclosureTemplate == nil {
            Self.disclosureTemplate = super.makeView(withIdentifier: identifier, owner: owner) as? NSButton
        }
        guard let template = Self.disclosureTemplate, let copy = Self.copy(of: template) else {
            return super.makeView(withIdentifier: identifier, owner: owner)
        }
        copy.target = self
        return copy
    }

    private func dequeueFromTableView(_ identifier: NSUserInterfaceItemIdentifier, owner: Any?) -> NSView? {
        typealias Make = @convention(c) (AnyObject, Selector, NSUserInterfaceItemIdentifier, Any?) -> NSView?
        let selector = #selector(NSTableView.makeView(withIdentifier:owner:))
        guard let imp = class_getMethodImplementation(NSTableView.self, selector) else { return nil }
        return unsafeBitCast(imp, to: Make.self)(self, selector, identifier, owner)
    }

    private static func copy(of button: NSButton) -> NSButton? {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: button, requiringSecureCoding: false),
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = false
        let copy = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSButton
        copy?.imagePosition = button.imagePosition
        // the template's tint is whatever the last key change left; nothing would ever update a copy's
        copy?.contentTintColor = nil
        return copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        super.draggingExited(sender)
        (delegate as? WorkspaceSidebar.Coordinator)?.finishDraggingSequence()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        // standard Mac list behavior: keep a multi-selection when right-clicking one of its selected rows,
        // narrow to the clicked session when right-clicking outside it.
        if row >= 0, let node = item(atRow: row) as? SidebarNode, node.kind == .session,
           !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return (delegate as? WorkspaceSidebar.Coordinator)?.menu(forRow: row)
    }

    override func mouseDown(with event: NSEvent) {
        // NSTableView treats Control-click as a plain click and ignores a left-button event handed to
        // rightMouseDown, so the secondary-click convention has to open the menu here.
        if event.modifierFlags.contains(.control) {
            if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
        } else {
            super.mouseDown(with: event)
        }
        // after the click is handled, hand keyboard focus back to the terminal; row selection persists
        // (model state), only first responder moves. Skipped mid-rename by the coordinator.
        (delegate as? WorkspaceSidebar.Coordinator)?.focusActiveTerminal()
    }
}
