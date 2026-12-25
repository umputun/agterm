import agtermCore
import AppKit

/// The workspace row's inline "+". NSButton fires its action on a Control-click, so that click goes up the
/// responder chain to `SidebarOutlineView.mouseDown`, which opens the row menu as right-click does.
final class AddSessionButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.control) else { return super.mouseDown(with: event) }
        nextResponder?.mouseDown(with: event)
    }
}

struct CompanionStatus: Equatable {
    let name: String
    let indicator: AgentIndicator
}

/// An `NSTableCellView` with a leading icon, the name field, and a trailing badge. The icon is the inherited
/// `cell.imageView` (2x2 grid for a workspace, outlined terminal for a session), so AppKit re-tints it white on
/// a selected row; the name is `cell.textField`, which the rename and selection wiring drives.
class SidebarCellView: NSTableCellView {
    /// Trailing unseen-notification count — a session's `unseenCount` or a collapsed workspace's roll-up; 0 hides.
    let badge = BadgeView()

    /// Agent-status glyph fed from the session's `agentIndicator`; hidden on `.idle` (workspace rows always idle).
    let statusIcon = StatusIconView()

    /// companionMarker shows on a folded parent whose hidden companions have an agent status, beside the parent's
    /// own status glyph rather than replacing it; session cells only.
    var companionMarker: NSImageView?
    var companionMarkerWidthConstraint: NSLayoutConstraint?

    /// progressBar shows the session's OSC 9;4 report under the name; a workspace cell never adds it.
    let progressBar = SidebarProgressBar()

    func setProgress(_ shown: ShownProgress?) {
        progressBar.apply(shown)
        updateNameTooltip()
    }

    /// titleCenter centers the name on the row; its constant carries the density's `titleLift`, reset on every
    /// configure since a reused cell keeps the density it was built with.
    var titleCenter: NSLayoutConstraint?

    /// setCompanionMarker requires companions most urgent first.
    func setCompanionMarker(_ companions: [CompanionStatus]) {
        guard let companionMarker, let companionMarkerWidthConstraint else { return }
        companionMarker.isHidden = companions.isEmpty
        companionMarkerWidthConstraint.constant = companions.isEmpty ? 0 : 14
        if let lead = companions.first?.indicator {
            companionMarker.contentTintColor = GhosttyApp.shared.statusColor(for: lead.status, override: lead.color)
        }
        let label = companions.isEmpty ? nil
            : "companions: " + companions.map { "\($0.name) \($0.indicator.status.rawValue)" }.joined(separator: ", ")
        companionMarker.setAccessibilityLabel(label)
        companionMarker.toolTip = label
    }

    /// Inline "+" button between the name and the status icon, workspace cells only (nil for session cells).
    /// Set by the cell builder; `handleSingleClick` reads it to avoid toggling expansion on a click on it.
    var addButton: NSButton?

    /// Width of `addButton`, toggled between 0 and the glyph width by `setAddButtonVisible` — the
    /// collapse-the-slot convention of `StatusIconView.widthConstraint`, so an idle row's name reclaims it.
    var addButtonWidthConstraint: NSLayoutConstraint?

    private static let addButtonWidth: CGFloat = 16

    var iconWidthConstraint: NSLayoutConstraint?
    var iconGapConstraint: NSLayoutConstraint?

    static let iconInset: CGFloat = 2
    static let iconWidth: CGFloat = 16
    static let iconGap: CGFloat = 6

    /// notice is the remote presentation warning.
    var notice: String? {
        didSet { applyNotice() }
    }

    func setIconVisible(_ visible: Bool) {
        imageView?.isHidden = !visible
        iconWidthConstraint?.constant = visible ? Self.iconWidth : 0
        iconGapConstraint?.constant = visible ? Self.iconGap : 0
        applyNotice()
    }

    private func applyNotice() {
        imageView?.toolTip = imageView?.isHidden == false ? notice : nil
        updateNameTooltip()
    }

    /// The row's tint, applied by `setColors` so a selection change keeps it; nil restores the theme colors.
    var tint: SidebarTint? {
        didSet { imageView?.setAccessibilityValue(tint.map { "\($0.color.rawValue) tint" }) }
    }
    private var hoverTrackingArea: NSTrackingArea?
    var mouseButtonsDown: () -> Bool = { false }

    func updateAddButton() {
        guard let addButton, let window else { return }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        // an unclipped view's visibleRect reaches past its bounds
        let hovered = window.isKeyWindow && bounds.intersection(visibleRect).contains(pointer)
        // entering during a drag can miss mouseEntered and its paired mouseExited
        let canShow = !addButton.isHidden || !mouseButtonsDown()
        setAddButtonVisible(hovered && canShow && !GhosttyApp.shared.hiddenInterfaceElements.contains(.workspaceAddSession))
    }

    /// Reveals or collapses the inline "+": the Finder/Xcode hover convention, so an idle row shows no button
    /// and the roll-up badge keeps its slot. Reset hidden when a reused cell is reconfigured. No-op for session cells.
    func setAddButtonVisible(_ visible: Bool) {
        guard let addButton, let addButtonWidthConstraint else { return }
        addButton.isHidden = !visible
        addButtonWidthConstraint.constant = visible ? Self.addButtonWidth : 0
    }

    override func layout() {
        super.layout()
        updateNameTooltip()
    }

    /// Reveals the full name on hover, but only while the row is too narrow to show it: the label truncates by
    /// tail and nothing else exposes what was cut. A tooltip repeating already-visible text would be noise, so
    /// the width decides. Runs from `layout`, so dragging the sidebar divider re-evaluates it. Skipped mid-rename
    /// — the field editor holds the text then, and `stringValue` is whatever has been typed so far.
    /// A hidden icon's `notice` and a shown progress report also appear when the name fits.
    private func updateNameTooltip() {
        guard let field = textField, field.currentEditor() == nil else { return }
        let available = field.cell?.titleRect(forBounds: field.bounds).width ?? field.bounds.width
        let name = field.attributedStringValue.size().width > available ? field.stringValue : nil
        let hiddenNotice = imageView?.isHidden == true ? notice : nil
        let parts = [name, hiddenNotice, progressBar.shown?.label].compactMap(\.self)
        field.toolTip = parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    // hover tracking for the "+" reveal, workspace cells only (session cells have no button to show)
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea); self.hoverTrackingArea = nil }
        guard addButton != nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateAddButton()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setAddButtonVisible(false)
    }

    /// setColors tints row text and icons from the theme for the row's real selection state, except the parts
    /// a row `tint` colors, which keep it selected or not. Never drive it from `backgroundStyle`, which AppKit
    /// flips only while the table is first responder.
    func setColors(selected: Bool) {
        let color = Self.themeTextColor(selected: selected)
        let tintColor = tint.map { NSColor.tint($0.color) }
        textField?.textColor = tint?.shows(.name) == true ? tintColor : color
        let iconAlpha: CGFloat = selected ? 0.85 : 0.6
        imageView?.contentTintColor = tint?.shows(.icon) == true ? tintColor : color.withAlphaComponent(iconAlpha)
        addButton?.contentTintColor = color.withAlphaComponent(iconAlpha)
    }

    /// themeTextColor is the row text color the theme gives for a selection state, never a row tint.
    static func themeTextColor(selected: Bool) -> NSColor {
        let app = GhosttyApp.shared
        return selected
            ? (app.terminalSelectionForegroundColor ?? app.terminalForegroundColor ?? .white)
            : (app.terminalForegroundColor ?? .labelColor)
    }
}

/// A small filled accent capsule showing an unseen-notification count, custom-drawn (not an `NSTextField`) so
/// capsule and text center cleanly at row size. A single digit reads as a circle (min width = height). Exposed
/// to accessibility as a `notify-badge` static text.
final class BadgeView: NSView {
    /// The count to show, capped at `99+`. Drives `intrinsicContentSize` and redraw.
    var count = 0 {
        didSet {
            guard count != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
            setAccessibilityValue(label)
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("notify-badge")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    private static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .bold)
    // leading-edge gap so the capsule keeps air from the status glyph to its left; a count-0 badge collapses
    // fully and lets that glyph sit flush.
    private static let leadingGap: CGFloat = 4
    private var textAttributes: [NSAttributedString.Key: Any] { [.font: Self.font, .foregroundColor: NSColor.white] }
    private var label: String { count > 99 ? "99+" : String(count) }

    override var intrinsicContentSize: NSSize {
        let height: CGFloat = 16
        // `isHidden` alone does NOT collapse a view in Auto Layout, so a count-0 badge would reserve a trailing
        // slot and push the status glyph in from the right edge; zero width lets the name reclaim it.
        guard count > 0 else { return NSSize(width: 0, height: height) }
        let capsule = max((label as NSString).size(withAttributes: textAttributes).width + 9, height)
        return NSSize(width: capsule + Self.leadingGap, height: height)
    }

    override func draw(_: NSRect) {
        let capsule = NSRect(x: Self.leadingGap, y: 0, width: bounds.width - Self.leadingGap, height: bounds.height)
        let radius = capsule.height / 2
        // systemRed (the conventional unread color) reads on dark rows and on the accent-colored selected row,
        // where an accent capsule would blend in.
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: capsule, xRadius: radius, yRadius: radius).fill()
        let text = label as NSString
        let size = text.size(withAttributes: textAttributes)
        let origin = NSPoint(x: capsule.minX + (capsule.width - size.width) / 2, y: (capsule.height - size.height) / 2)
        text.draw(at: origin, withAttributes: textAttributes)
    }
}

/// A small SF-Symbol agent-status glyph left of the count badge: by default a `circle.fill` tinted
/// lavender-grey for `active`, amber for `blocked`, green for `completed`; a Settings shape or a per-call
/// `session.status --shape` swaps the silhouette, so shape carries the state alongside the tint. Hidden on
/// `.idle`. Accessibility: an `agent-status` static text whose value is the state name (XCUITest matches
/// `app.staticTexts["agent-status"]`; neither tint nor silhouette is observable there). Blink is a layer
/// `opacity` `CABasicAnimation` (autoreverse/repeat), added only while visible AND blinking.
final class StatusIconView: NSImageView {
    private static let blinkKey = "agent-status-blink"
    private static let glyphWidth: CGFloat = 16
    /// Symbol point size of the glyph; the Settings shape picker previews options at the same size, so an
    /// option looks like the glyph it installs.
    static let glyphPointSize: CGFloat = 13

    /// The view's width, collapsed to 0 on `.idle` so a status-less row reclaims the slot (its label truncates
    /// full-width); `glyphWidth` when a glyph shows. Activated in init, toggled in `apply`.
    private lazy var widthConstraint = widthAnchor.constraint(equalToConstant: 0)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityIdentifier("agent-status")
        widthConstraint.isActive = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    /// apply renders the indicator's tinted glyph and updates tooltip + accessibility value to the state name;
    /// `.idle` hides the view and stops the blink.
    func apply(_ indicator: AgentIndicator) {
        toolTip = indicator.status.tooltipText
        guard indicator.status != .idle else {
            isHidden = true
            image = nil
            widthConstraint.constant = 0
            setAccessibilityValue(AgentStatus.idle.rawValue)
            stopBlink()
            return
        }
        isHidden = false
        image = Self.icon(for: indicator.status, override: indicator.color, shape: indicator.shape)
        widthConstraint.constant = Self.glyphWidth
        setAccessibilityValue(indicator.status.rawValue)
        let shouldBlink = indicator.blink && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if shouldBlink { startBlink() } else { stopBlink() }
    }

    private func startBlink() {
        guard layer?.animation(forKey: Self.blinkKey) == nil else { return }
        let blink = CABasicAnimation(keyPath: "opacity")
        blink.fromValue = 1.0
        blink.toValue = 0.2
        blink.duration = 0.5
        blink.autoreverses = true
        blink.repeatCount = .greatestFiniteMagnitude
        layer?.add(blink, forKey: Self.blinkKey)
    }

    private func stopBlink() {
        layer?.removeAnimation(forKey: Self.blinkKey)
    }

    private static func icon(for status: AgentStatus, override colorHex: String?, shape: StatusShape?) -> NSImage? {
        guard status != .idle else { return nil } // unreachable: `apply` returns early on `.idle` before drawing
        // symbol + color come from the shared resolvers, so this glyph and the SwiftUI StatusGlyph stay
        // identical, per-call `--shape`/`--color` overrides included.
        let weight = GhosttyApp.shared.statusSymbolWeight(for: status, override: shape)
        let config = NSImage.SymbolConfiguration(pointSize: Self.glyphPointSize, weight: weight)
            .applying(NSImage.SymbolConfiguration(paletteColors: [GhosttyApp.shared.statusColor(for: status, override: colorHex)]))
        let symbol = GhosttyApp.shared.statusSymbolName(for: status, override: shape)
        return NSImage(systemSymbolName: symbol, accessibilityDescription: status.rawValue)?
            .withSymbolConfiguration(config)
    }
}

/// Row view drawing its own selection pill in `drawBackground`, so the selection is the terminal's
/// `selection-background` color in every state. The table's `selectionHighlightStyle` is `.none` (`makeNSView`),
/// or AppKit paints a gray unemphasized fill whenever the sidebar isn't first responder (the normal case, since
/// focus lives in the terminal), overriding a custom `drawSelection`. `isEmphasized` is overridden so the row
/// redraws on a window key-state change (dimmer for a background window).
///
/// It is also the single source of truth for the cell's selection tint: `isSelected` (the state the pill draws
/// from) re-tints the hosted `SidebarCellView` whenever AppKit updates it, and `didAddSubview` tints a cell the
/// moment it attaches. Otherwise pill and text color desync — and on the many themes where
/// `foreground == selection-background` (the inverted-selection idiom), a stale tint renders the text invisible.
final class SidebarRowView: NSTableRowView {
    private static let keyAlpha: CGFloat = 0.13
    private static let inactiveAlpha: CGFloat = 0.07

    // the overhang pill is a sublayer drawn past the row's edge: it needs the row's own layer, unclipped, where
    // NSTableRowView clips by default
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isEmphasized: Bool {
        get { window?.isKeyWindow ?? false }
        // isEmphasized is derived from the window's key state; the setter only triggers a redraw.
        // swiftlint:disable:next unused_setter_value
        set { needsDisplay = true }
    }

    override var isSelected: Bool {
        didSet {
            guard isSelected != oldValue else { return }
            // AppKit won't redraw with selectionHighlightStyle == .none; re-tint the cell from the pill's state.
            needsDisplay = true
            retintCellViews()
            applyDisclosureAppearance()
        }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        // a cell materialized into an already-selected row (reload/expand row-map flux can make the cell
        // builder's own selection lookup miss) picks up the row's live state on attach.
        (subview as? SidebarCellView)?.setColors(selected: isSelected)
        if subview.identifier == NSOutlineView.disclosureButtonIdentifier { applyDisclosureAppearance() }
    }

    private func retintCellViews() {
        for case let cell as SidebarCellView in subviews { cell.setColors(selected: isSelected) }
    }

    /// applyDisclosureAppearance gives a selected row's triangle the appearance that matches the selected row
    /// text, since AppKit colors it from appearance alone and the outline's pin reads the sidebar background,
    /// not the pill. An unselected triangle inherits that pin.
    func applyDisclosureAppearance() {
        let appearance = isSelected ? Self.selectedTriangleAppearance() : nil
        for subview in subviews where subview.identifier == NSOutlineView.disclosureButtonIdentifier {
            subview.appearance = appearance
        }
    }

    private static func selectedTriangleAppearance() -> NSAppearance? {
        guard let text = SidebarCellView.themeTextColor(selected: true).usingColorSpace(.sRGB) else { return nil }
        let textIsDark = ThemeBrightness.isDark(red: Double(text.redComponent), green: Double(text.greenComponent),
                                                blue: Double(text.blueComponent))
        return NSAppearance(named: textIsDark ? .aqua : .darkAqua)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        var rect = selectionRect
        let color = isSelected ? pillColor : nil
        // AppKit draws drop feedback into the row after this, under any sublayer, so a drop target keeps its pill in-row
        let overhangs = rect.minX < bounds.minX && !isTargetForDropOperation
        updateOverhangPill(overhangs ? color : nil, rect: rect)
        guard let color, !overhangs else { return }
        if rect.minX < bounds.minX {
            rect.size.width -= bounds.minX - rect.minX
            rect.origin.x = bounds.minX
        }
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: Self.pillRadius, yRadius: Self.pillRadius).fill()
    }

    private static let pillRadius: CGFloat = 7

    private var pillColor: NSColor {
        if let selection = GhosttyApp.shared.terminalSelectionBackgroundColor {
            return selection.withAlphaComponent(isEmphasized ? 1 : 0.55)
        }
        return (GhosttyApp.shared.terminalForegroundColor ?? .white)
            .withAlphaComponent(isEmphasized ? Self.keyAlpha : Self.inactiveAlpha)
    }

    private var overhangPill: CAShapeLayer?

    private func updateOverhangPill(_ color: NSColor?, rect: NSRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let color else {
            overhangPill?.isHidden = true
            return
        }
        let pill = overhangPill ?? CAShapeLayer()
        if overhangPill == nil {
            overhangPill = pill
            layer?.insertSublayer(pill, at: 0)
        }
        pill.path = CGPath(roundedRect: rect, cornerWidth: Self.pillRadius, cornerHeight: Self.pillRadius, transform: nil)
        pill.fillColor = color.cgColor
        pill.isHidden = false
    }

    /// selectionRect is the pill's frame in the row.
    var selectionRect: NSRect {
        let outline = superview as? SidebarOutlineView
        let minX = outline.map { $0.selectionMinX(atRow: $0.row(for: self)) } ?? 8
        let inset = GhosttyApp.shared.sidebarDensity.selectionInset
        let pill = bounds.insetBy(dx: 0, dy: inset)
        return NSRect(x: pill.minX + minX, y: pill.minY, width: pill.width - minX - 8, height: pill.height)
    }
}

/// A stable reference-type node fed to `NSOutlineView`, which keys item identity and expansion state by object
/// identity (`===`) — nodes must be the SAME instances across reloads, never fresh structs. The coordinator
/// caches one per workspace/session id and rebuilds only the child lists.
final class SidebarNode {
    enum Kind {
        case workspace, session

        var iconElement: InterfaceElement { self == .workspace ? .workspaceIcons : .sessionIcons }
    }

    let kind: Kind
    let id: UUID
    /// Workspace child nodes, repopulated from the store on each rebuild. Empty for session nodes.
    var children: [SidebarNode] = []

    init(kind: Kind, id: UUID) {
        self.kind = kind
        self.id = id
    }
}

/// SidebarProgressBar is a session row's 2-point OSC 9;4 bar under the name: an accent fill for a running percent,
/// red for an error, amber for a pause, the whole track when either has no percent, and a sliding segment while
/// indeterminate, held still in the middle under Reduce Motion.
final class SidebarProgressBar: NSView {
    static let height: CGFloat = 2
    private static let trackColor = NSColor(agtermHex: "#3b3d47") ?? .tertiaryLabelColor
    private static let segmentShare: CGFloat = 0.3
    private let fill = CALayer()
    private(set) var shown: ShownProgress?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = Self.height / 2
        layer?.addSublayer(fill)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityIdentifier("session-progress")
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged),
                                               name: .agtermAccessibilityDisplayOptionsChanged, object: nil)
    }

    @objc private func motionPreferenceChanged() { needsLayout = true }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // reconfiguring a reused cell with the same report must not restart the indeterminate slide
    func apply(_ next: ShownProgress?) {
        guard next != shown else { return }
        shown = next
        isHidden = next == nil
        toolTip = next?.label
        setAccessibilityValue(next?.label)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layer?.backgroundColor = Self.trackColor.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.removeAnimation(forKey: "slide")
        defer { CATransaction.commit() }
        guard let progress = shown?.progress else { return }
        fill.backgroundColor = switch progress.state {
        case .set, .indeterminate: NSColor.controlAccentColor.cgColor
        case .error: NSColor.systemRed.cgColor
        case .pause: NSColor.systemOrange.cgColor
        }
        guard progress.state == .indeterminate else {
            let share = progress.percent.map { CGFloat($0) / 100 } ?? 1
            fill.frame = CGRect(x: 0, y: 0, width: bounds.width * share, height: bounds.height)
            return
        }
        let width = bounds.width * Self.segmentShare
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            fill.frame = CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: bounds.height)
            return
        }
        fill.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = -width / 2
        slide.toValue = bounds.width + width / 2
        slide.duration = 1.4
        slide.repeatCount = .infinity
        fill.add(slide, forKey: "slide")
    }
}
