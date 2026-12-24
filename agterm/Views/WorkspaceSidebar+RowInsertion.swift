import AppKit

/// Session rows added or removed under unchanged containers are applied in place rather than by `reloadData`.
/// A reload re-parents every row view into the outline, and macOS 27 AppKit leaves a stale
/// `_effectiveSemanticContext` and `_effectiveGlassMaterialContext` dependency on the outline per re-parent and never
/// prunes it, so every full reload grows the outline by two entries per visible row, without bound.
extension WorkspaceSidebar.Coordinator {
    /// The child ids of every container row, keyed by its id, the outline root under nil. A workspace is always a
    /// container; a session only while it holds companions, so a first or last companion changes the key set.
    static func rowLayout(of roots: [SidebarNode]) -> [UUID?: [UUID]] {
        var layout: [UUID?: [UUID]] = [nil: roots.map(\.id)]
        var pending = roots
        while let node = pending.popLast() {
            guard node.kind == .workspace || !node.children.isEmpty else { continue }
            layout[node.id] = node.children.map(\.id)
            pending += node.children
        }
        return layout
    }

    /// Applies `old` to `new` as row removals and insertions when that is all the change is, and returns false having
    /// touched nothing otherwise: a container appearing or going, a reorder, or a row moving between containers.
    func applyRowInsertionsAndRemovals(from old: [UUID?: [UUID]], to new: [UUID?: [UUID]], in outline: NSOutlineView) -> Bool {
        guard Set(old.keys) == Set(new.keys) else { return false }
        var edits: [(parent: SidebarNode?, removed: IndexSet, inserted: IndexSet)] = []
        var removedIDs = Set<UUID>()
        var insertedIDs = Set<UUID>()
        for (key, ids) in new {
            let difference = ids.difference(from: old[key] ?? [])
            guard !difference.isEmpty else { continue }
            let parent = key.flatMap { nodeCache[$0] }
            // AppKit ignores an edit under a parent that is not on screen and expanded
            if key != nil {
                guard let parent, outline.row(forItem: parent) >= 0, outline.isItemExpanded(parent) else { return false }
            }
            var removed = IndexSet()
            var inserted = IndexSet()
            for change in difference {
                switch change {
                case let .remove(offset, id, _):
                    removed.insert(offset)
                    removedIDs.insert(id)
                case let .insert(offset, id, _):
                    inserted.insert(offset)
                    insertedIDs.insert(id)
                }
            }
            edits.append((parent, removed, inserted))
        }
        guard !edits.isEmpty, removedIDs.isDisjoint(with: insertedIDs) else { return false }
        outline.beginUpdates()
        for edit in edits {
            // removal offsets index the old children and insertion offsets the new, so all removals go first
            if !edit.removed.isEmpty { outline.removeItems(at: edit.removed, inParent: edit.parent, withAnimation: []) }
            if !edit.inserted.isEmpty { outline.insertItems(at: edit.inserted, inParent: edit.parent, withAnimation: []) }
        }
        outline.endUpdates()
        return true
    }

    /// reloadRow reloads a row and keeps its hover "+" up: the pointer has not moved, so a second click there must still
    /// add a session rather than fold the workspace.
    func reloadRow(of node: SidebarNode, in outline: NSOutlineView) {
        func cell() -> SidebarCellView? {
            let row = outline.row(forItem: node)
            return row < 0 ? nil : outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView
        }
        let showsAddButton = cell()?.addButton?.isHidden == false
        outline.reloadItem(node)
        if showsAddButton { cell()?.setAddButtonVisible(true) }
    }

    /// reloadAllRows is `reloadData` that keeps the hover "+" up as `reloadRow` does, for a first session in a folded
    /// workspace. Only a workspace whose own rows changed since `old` keeps it: a reveal elsewhere can still move the row
    /// from under the pointer after this returns.
    func reloadAllRows(in outline: NSOutlineView, from old: [UUID?: [UUID]]) {
        func cell(_ row: Int, make: Bool) -> SidebarCellView? {
            outline.view(atColumn: 0, row: row, makeIfNecessary: make) as? SidebarCellView
        }
        let hovered = (0 ..< outline.numberOfRows).first { cell($0, make: false)?.addButton?.isHidden == false }
        let node = hovered.flatMap(outline.item(atRow:)) as? SidebarNode
        let top = hovered.map { outline.rect(ofRow: $0).minY }
        outline.reloadData()
        guard let node, let top, old[node.id] != node.children.map(\.id) else { return }
        let row = outline.row(forItem: node)
        guard row >= 0, outline.rect(ofRow: row).minY == top else { return }
        cell(row, make: true)?.setAddButtonVisible(true)
    }
}
