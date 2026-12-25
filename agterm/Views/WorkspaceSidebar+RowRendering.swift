import agtermCore
import AppKit

/// `WorkspaceSidebar.Coordinator` row rendering — the `NSOutlineViewDelegate` cell/row builders and their
/// helpers, split out to keep `WorkspaceSidebar.swift` under the swiftlint size limit. The lazy icon caches
/// and `rowIcon`/`rowLabel(for:workspaceName:)` stay in the main file (lazy stored properties can't live in
/// an extension, and those two are shared with the reconcile path).
extension WorkspaceSidebar.Coordinator {
    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? SidebarNode else { return false }
        return node.kind == .session
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("sidebar-row")
        if let reused = outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarRowView { return reused }
        let view = SidebarRowView()
        view.identifier = identifier
        return view
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let base = GhosttyApp.shared.sidebarFontSize
        let density = GhosttyApp.shared.sidebarDensity
        guard let node = item as? SidebarNode, node.kind == .session, sessionInfo(forSession: node.id) != nil else {
            return AppSettings.sidebarRowHeight(fontSize: base, density: density)
        }
        return SidebarInfoMetrics.rowHeight(base: base, density: density)
    }

    /// updateRowHeight re-asks a row's height without AppKit's default animation: a reload that lands while the
    /// height animates leaves the new cell misplaced for good.
    func updateRowHeight(of node: SidebarNode, in outline: NSOutlineView) {
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            outline.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
        }
    }

    /// sessionInfo is the info line a session row shows, shared by the height, the cell builder and the row diff.
    /// The display setting gates drawing only, so a hidden line keeps its value and its timer.
    func sessionInfo(forSession id: UUID) -> [SessionInfoSpan]? {
        guard showsSessionInfo else { return nil }
        return store.session(withID: id)?.effectiveInfo?.spans
    }

    /// sessionInfo(for:) is the same line for a caller that already holds the session, sparing the id lookup.
    func sessionInfo(for session: Session) -> [SessionInfoSpan]? {
        showsSessionInfo ? session.effectiveInfo?.spans : nil
    }

    private var showsSessionInfo: Bool {
        switch GhosttyApp.shared.sessionInfoDisplay {
        case .off: false
        case .flagged: store.sidebarMode == .flagged
        case .always: true
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let info = node.kind == .session ? sessionInfo(forSession: node.id) : nil
        let name = node.kind == .workspace ? "workspace-cell" : (info == nil ? "session-cell" : "session-info-cell")
        let identifier = NSUserInterfaceItemIdentifier(name)
        let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? SidebarCellView) ?? makeCell(identifier: identifier)

        let field = cell.textField!
        (field.cell as? SidebarNameFieldCell)?.renameController = renameController
        cell.titleCenter?.constant = -GhosttyApp.shared.sidebarDensity.titleLift
        field.delegate = renameController
        // a reused cell may carry editing state from a prior rename; reset to label
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false
        // a recycled cell may carry the prior row's badge/hover state; reset before use. NOT the status
        // glyph: each branch assigns it in full, and an idle round-trip restarts the blink on reload.
        applyBadge(toCell: cell, count: 0)
        cell.setAddButtonVisible(false)
        cell.mouseButtonsDown = foldBack.mouseButtonsDown
        cell.addButton?.isEnabled = !store.serverActionsBlocked
        cell.notice = nil
        cell.setIconVisible(!GhosttyApp.shared.hiddenInterfaceElements.contains(node.kind.iconElement))
        switch node.kind {
        case .workspace:
            let workspace = store.workspaces.first(where: { $0.id == node.id })
            // workspaces carry no agent status; the idle apply collapses the glyph slot
            cell.statusIcon.apply(AgentIndicator())
            cell.setProgress(nil)
            field.stringValue = workspace?.name ?? ""
            field.font = .systemFont(ofSize: GhosttyApp.shared.sidebarFontSize, weight: GhosttyApp.shared.sidebarWorkspaceWeight.fontWeight)
            field.setAccessibilityIdentifier("workspace-row")
            // expose the workspace name so app.staticTexts["workspace 1"] resolves
            field.setAccessibilityLabel(workspace?.name ?? "")
            // roll-up badge so an unseen notification stays visible when the workspace is collapsed
            // (gated by the Settings badge toggle, like the session badge below)
            applyBadge(toCell: cell, count: effectiveUnseen(workspace.map { displayedUnseen(for: $0, shows: rowFilter()) } ?? 0))
            // a workspace in the focus set draws the SAME grid glyph at BLACK weight, keyed on MEMBERSHIP
            // alone and NOT on `focusEnabled` — so the marked set stays legible with the filter off, while
            // looking at the whole tree.
            cell.imageView?.image = store.focusedWorkspaceIDs.contains(node.id) ? focusedWorkspaceIcon : workspaceIcon
            cell.imageView?.setAccessibilityIdentifier("workspace-icon")
            cell.tint = workspace?.tint
        case .session:
            field.stringValue = rowLabel(forSession: node.id)
            field.font = .systemFont(ofSize: GhosttyApp.shared.sidebarFontSize)
            field.setAccessibilityIdentifier("session-row")
            let session = store.session(withID: node.id)
            // the row's value carries its name, so the companion role goes in the label
            field.setAccessibilityLabel(session?.parentID != nil ? "companion" : nil)
            cell.setCompanionMarker(foldedAttention(forSession: node.id, projected: store.projectedSessionIDs))
            applyBadge(toCell: cell, count: effectiveUnseen(session.map(store.countedUnseen(of:)) ?? 0))
            cell.statusIcon.apply(effectiveIndicator(forSession: node.id))
            cell.setProgress(rowProgress(for: session))
            // the split-rectangle icon (matching the toolbar split button) shows in BOTH modes so a split
            // stays distinguishable at a glance, and `hasSplit` keeps it while merely hidden. Only the
            // filled `flagged` variant is tree-mode only — every row in the flat flagged view is flagged,
            // so the fill would be noise.
            let showSplitIcon = session?.hasSplit == true
            let flagged = store.sidebarMode == .tree && session?.flagged == true
            let notice = session.flatMap(presentationNotice(for:))
            cell.imageView?.image = session?.content == .page
                ? (flagged ? flaggedPageSessionIcon : pageSessionIcon)
                : iconForSession(split: showSplitIcon, axis: session?.splitAxis ?? .leftRight, flagged: flagged,
                                 remote: session?.remoteHost != nil, disconnected: notice != nil)
            cell.notice = notice
            cell.imageView?.setAccessibilityIdentifier("session-icon")
            cell.tint = session?.tint
            if let info {
                (cell as? SidebarInfoCellView)?.apply(spans: info, base: GhosttyApp.shared.sidebarFontSize,
                                                      density: GhosttyApp.shared.sidebarDensity)
            }
        }
        // text/icon colors track the terminal theme, a selected row the selection foreground, and a row
        // tint overrides the parts it colors. This build-time pass is a first guess: row(forItem:) can
        // miss (-1) while the row map is in flux during a reload or expand/collapse animation.
        // SidebarRowView.didAddSubview re-asserts the colors from the row's live isSelected when the cell
        // attaches, and its isSelected didSet keeps them in step afterwards; refreshSelectionAppearance
        // re-runs it on theme changes.
        let selected = outlineView.selectedRowIndexes.contains(outlineView.row(forItem: item))
        cell.setColors(selected: selected)
        return cell
    }

    // offscreen cells pick up visibility when configured.
    func reapplyRowIconVisibility() {
        guard let outline = outlineView else { return }
        let hidden = GhosttyApp.shared.hiddenInterfaceElements
        for row in 0 ..< outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? SidebarNode,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView else { continue }
            cell.setIconVisible(!hidden.contains(node.kind.iconElement))
        }
    }

    /// rowProgress is the bar a session row draws, nil while Settings hides it.
    func rowProgress(for session: Session?) -> ShownProgress? {
        guard let session, !GhosttyApp.shared.hiddenInterfaceElements.contains(.sessionProgress) else { return nil }
        return store.shownProgress(of: session)
    }

    /// applyRowProgress redraws every realized session row's bar in place, so a report never reloads its row.
    func applyRowProgress() {
        guard let outline = outlineView else { return }
        for row in 0 ..< outline.numberOfRows {
            guard let node = outline.item(atRow: row) as? SidebarNode, node.kind == .session,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView else { continue }
            cell.setProgress(rowProgress(for: store.session(withID: node.id)))
        }
    }

    /// presentationNotice is the line a remote row shows while it has ended or its stream is not up.
    func presentationNotice(for session: Session) -> String? { store.remoteRowNotice(for: session) }

    /// Shows the unseen-notification `count` capsule on the row (hidden, zero-width when 0, so the
    /// name reclaims the space). The `notify-badge` accessibility hook lives on `BadgeView`.
    private func applyBadge(toCell cell: SidebarCellView, count: Int) {
        cell.badge.isHidden = count == 0
        cell.badge.count = count
    }

    /// iconForSession uses filled variants when flagged; the flat flagged view passes false. Remote rows use
    /// clouds, slashed for a notice; bold marks a split but is barely distinguishable when filled. Remote split
    /// axes share a glyph.
    private func iconForSession(split: Bool, axis: SplitAxis, flagged: Bool, remote: Bool,
                                disconnected: Bool) -> NSImage? {
        if remote, disconnected {
            if flagged { return split ? flaggedRemoteDisconnectedSplitSessionIcon : flaggedRemoteDisconnectedSessionIcon }
            return split ? remoteDisconnectedSplitSessionIcon : remoteDisconnectedSessionIcon
        }
        if remote {
            if flagged { return split ? flaggedRemoteSplitSessionIcon : flaggedRemoteSessionIcon }
            return split ? remoteSplitSessionIcon : remoteSessionIcon
        }
        switch (split, axis, flagged) {
        case (true, .topBottom, true): return flaggedHorizontalSplitSessionIcon
        case (true, .topBottom, false): return horizontalSplitSessionIcon
        case (true, .leftRight, true): return flaggedSplitSessionIcon
        case (true, .leftRight, false): return splitSessionIcon
        case (false, _, true): return flaggedSessionIcon
        case (false, _, false): return sessionIcon
        }
    }

    /// Builds a view-based outline cell: a `SidebarCellView` with a leading icon (`cell.imageView`), the
    /// name `NSTextField` (`cell.textField`, made editable on demand by `beginEditing`), and a trailing
    /// notification badge. The name hugs and resists compression weakly while the icon and badge do so
    /// strongly, so the name truncates first and both stay whole.
    ///
    /// Workspace cells also get an inline "+" (`cell.addButton`) between the name and the status icon,
    /// revealed only on hover (the Finder/Xcode convention; `SidebarCellView.setAddButtonVisible`); it runs
    /// `addSessionButtonClicked`, the same path as the right-click "New Session" item.
    private func makeCell(identifier: NSUserInterfaceItemIdentifier) -> SidebarCellView {
        let infoCell = identifier.rawValue == "session-info-cell" ? SidebarInfoCellView() : nil
        let cell = infoCell ?? SidebarCellView()
        cell.identifier = identifier
        let isWorkspace = identifier.rawValue == "workspace-cell"
        // the title row centers in a band of plain row height, so an info row's name sits where a plain row's does
        let band = NSLayoutGuide()
        cell.addLayoutGuide(band)
        let bandHeight = band.heightAnchor.constraint(
            equalToConstant: AppSettings.sidebarRowHeight(fontSize: GhosttyApp.shared.sidebarFontSize,
                                                          density: GhosttyApp.shared.sidebarDensity))
        infoCell?.titleBandHeight = bandHeight
        let center = infoCell == nil ? cell.centerYAnchor : band.centerYAnchor

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        cell.addSubview(icon)
        cell.imageView = icon
        let iconWidth = icon.widthAnchor.constraint(equalToConstant: SidebarCellView.iconWidth)
        cell.iconWidthConstraint = iconWidth

        let field = SidebarNameField(labelWithString: "")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.lineBreakMode = .byTruncatingTail
        field.isEditable = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.addSubview(field)
        cell.textField = field
        let iconGap = field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: SidebarCellView.iconGap)
        cell.iconGapConstraint = iconGap
        let titleCenter = field.centerYAnchor.constraint(equalTo: center, constant: -GhosttyApp.shared.sidebarDensity.titleLift)
        cell.titleCenter = titleCenter

        let statusIcon = cell.statusIcon
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        cell.addSubview(statusIcon)

        let badge = cell.badge
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        cell.addSubview(badge)

        var constraints: [NSLayoutConstraint] = [
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: SidebarCellView.iconInset),
            icon.centerYAnchor.constraint(equalTo: center),
            iconWidth,
            icon.heightAnchor.constraint(equalToConstant: 16),
            iconGap,
            titleCenter,
            // chain: name (flex) | [+ button for workspace] | status icon | badge (trailing).
            // the status icon and badge hug their content, so the name truncates first and both stay whole.
            statusIcon.trailingAnchor.constraint(equalTo: badge.leadingAnchor),
            statusIcon.centerYAnchor.constraint(equalTo: center),
            // width is owned by StatusIconView (0 when idle, glyph-width otherwise) so an idle row
            // reclaims the slot; only the height is pinned here.
            statusIcon.heightAnchor.constraint(equalToConstant: 16),
            badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            badge.centerYAnchor.constraint(equalTo: center),
        ]

        if isWorkspace {
            let addBtn = makeAddSessionButton()
            cell.addSubview(addBtn)
            cell.addButton = addBtn
            // hover-revealed: starts hidden at zero width (setAddButtonVisible toggles the width
            // constraint, like StatusIconView), so an idle row's name gets the same -6 trailing
            // margin a session row has and the roll-up badge keeps its slot uncontested.
            let width = addBtn.widthAnchor.constraint(equalToConstant: 0)
            cell.addButtonWidthConstraint = width
            addBtn.isHidden = true
            constraints += [
                field.trailingAnchor.constraint(equalTo: addBtn.leadingAnchor, constant: -6),
                addBtn.trailingAnchor.constraint(equalTo: statusIcon.leadingAnchor),
                addBtn.centerYAnchor.constraint(equalTo: center),
                width,
                addBtn.heightAnchor.constraint(equalToConstant: 16),
            ]
        } else {
            let marker = NSImageView()
            marker.translatesAutoresizingMaskIntoConstraints = false
            marker.image = NSImage(systemSymbolName: "square.stack.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
            marker.setAccessibilityIdentifier("companion-marker")
            marker.isHidden = true
            cell.addSubview(marker)
            cell.companionMarker = marker
            let width = marker.widthAnchor.constraint(equalToConstant: 0)
            cell.companionMarkerWidthConstraint = width
            let bar = cell.progressBar
            bar.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(bar)
            constraints += [
                bar.leadingAnchor.constraint(equalTo: field.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: field.trailingAnchor),
                // an info line lifts into the name's band, so the bar goes under whichever line is last
                bar.topAnchor.constraint(equalTo: (infoCell?.infoField ?? field).bottomAnchor, constant: 1),
                bar.heightAnchor.constraint(equalToConstant: SidebarProgressBar.height),
                field.trailingAnchor.constraint(equalTo: marker.leadingAnchor, constant: -6),
                marker.trailingAnchor.constraint(equalTo: statusIcon.leadingAnchor),
                marker.centerYAnchor.constraint(equalTo: center),
                marker.heightAnchor.constraint(equalToConstant: 14),
                width,
            ]
        }

        constraints += [band.topAnchor.constraint(equalTo: cell.topAnchor), band.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                        band.trailingAnchor.constraint(equalTo: cell.trailingAnchor), bandHeight]
        if let infoCell {
            let info = infoCell.infoField
            info.translatesAutoresizingMaskIntoConstraints = false
            info.isSelectable = false
            info.lineBreakMode = .byTruncatingTail
            info.usesSingleLineMode = true
            info.cell?.truncatesLastVisibleLine = true
            info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            info.setAccessibilityIdentifier("session-info")
            cell.addSubview(info)
            let infoTop = info.topAnchor.constraint(equalTo: band.bottomAnchor,
                                                    constant: -GhosttyApp.shared.sidebarDensity.infoLineSpacing)
            infoCell.infoTop = infoTop
            constraints += [
                info.leadingAnchor.constraint(equalTo: field.leadingAnchor),
                info.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                infoTop,
            ]
        }

        NSLayoutConstraint.activate(constraints)
        return cell
    }

    /// applyAddButtonEnabled sets every shown workspace row's "+" to whether a new session can be made now.
    func applyAddButtonEnabled(_ enabled: Bool) {
        guard let outline = outlineView else { return }
        for row in 0..<outline.numberOfRows {
            (outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCellView)?.addButton?.isEnabled = enabled
        }
    }

    private func makeAddSessionButton() -> NSButton {
        let btn = AddSessionButton()
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.isBordered = false
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        btn.image = NSImage(systemSymbolName: InterfaceElement.workspaceAddSession.symbolName!, accessibilityDescription: "New Session")?
            .withSymbolConfiguration(config)
        btn.image?.isTemplate = true
        btn.imageScaling = .scaleProportionallyUpOrDown
        btn.contentTintColor = .secondaryLabelColor
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        btn.setAccessibilityIdentifier("workspace-add-session")
        btn.setAccessibilityLabel("New Session")
        btn.target = self
        btn.action = #selector(addSessionButtonClicked(_:))
        return btn
    }

    // the cell path has only the node id; the reconcile path passes the loaded session and name to skip these O(n) lookups
    private func rowLabel(forSession id: UUID) -> String {
        guard let session = store.session(withID: id) else { return "" }
        let workspaceName = flaggedLayout == .flat ? store.workspace(forSession: id)?.name ?? "" : ""
        return rowLabel(for: session, workspaceName: workspaceName)
    }
}

private extension SidebarWorkspaceWeight {
    var fontWeight: NSFont.Weight {
        switch self {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }
}
