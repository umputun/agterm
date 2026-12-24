import AppKit
import agtermCore

extension WorkspaceSidebar.Coordinator {
    struct FoldBackState {
        /// held is the selected sessions and their groups at the last check, so only a move folds.
        var held: Set<UUID>?
        /// clickedAt is the uptime of the last click on a session or workspace row, its "+" included.
        var clickedAt = -TimeInterval.infinity
        /// clickWait is how long a second click can still follow the last one.
        var clickWait: TimeInterval { max(0, clickedAt + NSEvent.doubleClickInterval - ProcessInfo.processInfo.systemUptime) }
        var pending: DispatchWorkItem?
        /// mouseButtonsDown is system-wide; replaceable because a real click elsewhere answers it too.
        var mouseButtonsDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    }

    /// ownerNodes returns the workspace node holding `sessionID` and, for a nested companion, its parent's node, outermost
    /// first, so a reveal expands them in order.
    func ownerNodes(ofSession sessionID: UUID) -> [SidebarNode] {
        for workspace in roots {
            if workspace.children.contains(where: { $0.id == sessionID }) { return [workspace] }
            if let parent = workspace.children.first(where: { $0.children.contains { $0.id == sessionID } }) {
                return [workspace, parent]
            }
        }
        return []
    }

    /// foldBackAfterMove closes the revealed groups the selection left, once rows may move under the pointer.
    func foldBackAfterMove(landing: SidebarNode?) {
        let held = store.selectedGroupIDs.union(store.sidebarSelectionIDs).union([store.selectedSessionID].compactMap { $0 })
        guard held != foldBack.held else { return }
        foldBack.held = held
        foldBack.pending?.cancel()
        foldBack.pending = nil
        let left = store.leftRevealedGroupIDs
        guard !left.isEmpty else { return }
        if closeHold > 0 { scheduleClose(of: left) } else { close(left, landing: landing) }
    }

    /// rowsHold is how long rows must stay put: a second click can still follow, a drag may be under way, or a rename
    /// is open. Zero once they may move.
    var rowsHold: TimeInterval {
        if foldBack.clickWait > 0 { return foldBack.clickWait }
        return foldBack.mouseButtonsDown() || renameController.isRenameInFlight ? NSEvent.doubleClickInterval : 0
    }

    /// closeHold lets a pending name click go first: it may fold or keep one of the groups.
    private var closeHold: TimeInterval { pendingRowToggle == nil ? rowsHold : NSEvent.doubleClickInterval }

    private func scheduleClose(of groups: Set<UUID>) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            foldBack.pending = nil
            guard closeHold == 0 else { return scheduleClose(of: groups) }
            applyingSelection = true
            defer { applyingSelection = false }
            close(groups.intersection(store.leftRevealedGroupIDs), landing: store.selectedSessionID.flatMap { nodeCache[$0] })
        }
        foldBack.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + closeHold, execute: work)
    }

    /// close folds `groups` without saving, scrolling so `landing` keeps its place on screen where the list has room.
    private func close(_ groups: Set<UUID>, landing: SidebarNode?) {
        guard let outline = outlineView, let clip = outline.enclosingScrollView?.contentView else { return }
        func offset() -> CGFloat? {
            let row = landing.map(outline.row(forItem:)) ?? -1
            return row >= 0 ? outline.rect(ofRow: row).minY - clip.bounds.minY : nil
        }
        let before = offset()
        // a rebuild's own suppressed expansion can run this through `syncSelection`
        let suppressed = suppressExpansionPersist
        suppressExpansionPersist = true
        for id in groups {
            if let node = nodeCache[id], outline.isItemExpanded(node) { outline.collapseItem(node) }
        }
        suppressExpansionPersist = suppressed
        // a flagged layout may not render the group, so no callback removed it
        expandedParentIDs.subtract(groups)
        expandedWorkspaceIDs.subtract(groups)
        guard let before, before >= 0, before < clip.bounds.height, let after = offset() else { return }
        var bounds = clip.bounds
        bounds.origin.y += after - before
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        outline.enclosingScrollView?.reflectScrolledClipView(clip)
    }
}
