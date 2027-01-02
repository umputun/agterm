import Foundation

/// The message a control client posts over a session while it prepares something. `position` takes its
/// default when the caller omits it, so a decoded spec always carries an effective value the read-back can
/// report; `spinner` is optional throughout, its absence BEING the effective value.
public struct HudSpec: Codable, Equatable, Sendable {
    public let message: String
    public let detail: String?
    /// An optional animation beside the first line.
    public let spinner: HudSpinner?
    /// `#rrggbb` background for the panel's surface; nil keeps the session's terminal background.
    public let backgroundColor: String?
    /// Foreground color, updated in place. Defaults to the terminal foreground.
    public let textColor: String?
    /// Caller override for the panel's share of the pane WIDTH; nil lets `HudLayout` measure it from the
    /// message. There is no height counterpart — `HudLayout.heightPercent` owns why.
    public let sizePercent: Int?
    public let position: HudPosition
    /// Seconds after which the panel takes itself down, nil or 0 for one that stays until something closes
    /// it. Elapsed lifetime rather than viewing time: the clock runs while the session is unselected, its
    /// pane hidden or its window minimized, and expiry closes the panel without selecting anything.
    public let hideAfter: Double?
    /// markdown renders `message` through `HudMarkdown` instead of as centered plain text.
    public let markdown: Bool
    /// Point size fixed at open, inherited from the session when omitted.
    public let fontSize: Double?
    /// sticky drops the edge margin, so the panel sits flush against the edge or corner `position` names.
    /// `center` names no edge and ignores it.
    public let sticky: Bool
    /// frame false drops the border, the rounding and the blank row above and below the text. The opaque
    /// backing stays either way.
    public let frame: Bool
    /// Keep a fixed left edge while progress messages change length.
    public let alignLeading: Bool
    /// Local progress reservation in content rows. Other panes measure their own text.
    public internal(set) var reservedRows = 0

    /// maxTextLength caps `detail` and a plain `message` in `HudLayout.textLength`'s unit; a markdown message
    /// takes `maxMarkdownLength` instead.
    public static let maxTextLength = 256

    /// The longest auto-hide on offer. A bound the SCHEDULER can convert: it turns seconds into nanoseconds in
    /// a `UInt64`, which traps on a large enough Double, and a panel that hides a day from now is already past
    /// what anyone means by a message about work in flight.
    public static let maxHideAfter: Double = 86_400

    /// maxMarkdownLength caps a markdown `message` in `HudLayout.textLength`'s unit; `detail` keeps
    /// `maxTextLength`.
    public static let maxMarkdownLength = 4096

    public static let fontSizeRange: ClosedRange<Double> = 6...72

    public static func isValidFontSize(_ points: Double) -> Bool { fontSizeRange.contains(points) }

    /// Whether `seconds` can be scheduled. Rejected rather than clamped, so a caller who asked for something
    /// impossible hears about it instead of getting a duration nobody chose.
    public static func isValidHideAfter(_ seconds: Double) -> Bool {
        seconds.isFinite && seconds >= 0 && seconds <= maxHideAfter
    }

    /// The panel's own auto-hide, 0 when it stays. The one spelling of "is this panel timed", so the arming
    /// side and the read-back cannot disagree about what nil means.
    public var effectiveHideAfter: Double { hideAfter ?? 0 }

    public init(message: String, detail: String? = nil, spinner: HudSpinner? = nil,
                backgroundColor: String? = nil, textColor: String? = nil,
                sizePercent: Int? = nil, position: HudPosition = .defaultPosition,
                hideAfter: Double? = nil, markdown: Bool = false, fontSize: Double? = nil,
                sticky: Bool = false, frame: Bool = true, alignLeading: Bool = false, reservedRows: Int = 0) {
        self.hideAfter = hideAfter
        self.markdown = markdown
        self.fontSize = fontSize
        self.sticky = sticky
        self.frame = frame
        self.alignLeading = alignLeading
        self.reservedRows = max(0, min(reservedRows, Self.maxTextLength))
        self.message = message
        self.detail = detail
        self.spinner = spinner
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.sizePercent = sizePercent
        self.position = position
    }

    enum CodingKeys: String, CodingKey {
        case message, detail, spinner, backgroundColor, textColor, sizePercent, position, hideAfter, markdown
        case fontSize, sticky, frame, alignLeading
    }

    /// Updates keep the opening background and font size.
    func holdingCreationFields(of live: HudSpec) -> HudSpec {
        HudSpec(message: message, detail: detail, spinner: spinner, backgroundColor: live.backgroundColor,
                textColor: textColor, sizePercent: sizePercent, position: position, hideAfter: hideAfter,
                markdown: markdown, fontSize: live.fontSize, sticky: sticky, frame: frame,
                alignLeading: alignLeading, reservedRows: reservedRows)
    }

    func withSizePercent(_ percent: Int?) -> HudSpec {
        HudSpec(message: message, detail: detail, spinner: spinner, backgroundColor: backgroundColor,
                textColor: textColor, sizePercent: percent, position: position, hideAfter: hideAfter,
                markdown: markdown, fontSize: fontSize, sticky: sticky, frame: frame,
                alignLeading: alignLeading, reservedRows: reservedRows)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        message = try c.decode(String.self, forKey: .message)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        spinner = try c.decodeIfPresent(HudSpinner.self, forKey: .spinner)
        backgroundColor = try c.decodeIfPresent(String.self, forKey: .backgroundColor)
        textColor = try c.decodeIfPresent(String.self, forKey: .textColor)
        sizePercent = try c.decodeIfPresent(Int.self, forKey: .sizePercent)
        position = try c.decodeIfPresent(HudPosition.self, forKey: .position) ?? .defaultPosition
        hideAfter = try c.decodeIfPresent(Double.self, forKey: .hideAfter)
        markdown = try c.decodeIfPresent(Bool.self, forKey: .markdown) ?? false
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize)
        sticky = try c.decodeIfPresent(Bool.self, forKey: .sticky) ?? false
        alignLeading = try c.decodeIfPresent(Bool.self, forKey: .alignLeading) ?? false
        frame = try c.decodeIfPresent(Bool.self, forKey: .frame) ?? true
    }
}

/// A spinner reserves one cell for the glyph and one for the gap after it.
public enum HudSpinner: String, Codable, CaseIterable, Sendable {
    /// ASCII, so it renders in any font. The default for that reason.
    case bar
    case braille
    case circle
    case blocks
    /// A dot that blinks off rather than animating, for a panel that sits up for minutes.
    case dot

    /// The style a caller who asks for a spinner without naming one gets.
    public static let defaultStyle = HudSpinner.bar

    /// The read-back's spelling for a panel with NO spinner, and an ACCEPTED input on both the socket and
    /// the CLI: it is what `tree` reports, so a caller must be able to echo it straight back. A raw value no
    /// case uses, so it can never collide with a style name.
    public static let noneName = "none"

    /// The style names pipe-joined — the prose form for docs naming what the styles ARE.
    public static var validNamesList: String { allCases.map(\.rawValue).joined(separator: "|") }

    /// Everything a caller may PASS, `noneName` included, pipe-joined: the control server's rejection
    /// message. It lists more than `validNamesList` because `none` is accepted and is not a style — a
    /// rejection naming only the styles would refuse a value the dispatcher takes.
    public static var acceptedNamesList: String {
        (allCases.map(\.rawValue) + [noneName]).joined(separator: "|")
    }

    /// The same accepted set comma-joined — the prose form for `agtermctl --spinner-style` help and its
    /// local rejection, which must accept exactly what the socket does.
    public static var acceptedNamesPhrase: String {
        (allCases.map(\.rawValue) + [noneName]).joined(separator: ", ")
    }

    public var frames: [String] {
        switch self {
        case .bar: return ["|", "/", "-", "\\"]
        case .braille: return ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
        case .circle: return ["◐", "◓", "◑", "◒"]
        case .blocks: return ["▁", "▃", "▄", "▅", "▆", "▇", "▆", "▅", "▄", "▃"]
        case .dot: return ["●", "\u{00A0}"]
        }
    }

    /// Seconds between animation frames.
    public var interval: TimeInterval {
        switch self {
        case .bar: return 0.1
        case .braille, .blocks: return 0.08
        case .circle: return 0.12
        // a blink at an animation's rate reads as a flicker rather than a pulse
        case .dot: return 0.45
        }
    }

}

/// Where the panel sits in the pane: the nine anchors of a 3x3 grid, spelled exactly as
/// `BackgroundWatermark.Position` so `--position` means one thing across `session.background` and
/// `session.hud`. `CaseIterable` so dispatcher validation and CLI help derive from the cases rather than
/// repeating them.
public enum HudPosition: String, Codable, CaseIterable, Sendable {
    case topLeft = "top-left", topCenter = "top-center", topRight = "top-right"
    case centerLeft = "center-left", center, centerRight = "center-right"
    case bottomLeft = "bottom-left", bottomCenter = "bottom-center", bottomRight = "bottom-right"

    /// The bare spellings this enum shipped with, kept accepted so a caller written against `top`/`bottom`
    /// keeps working. They NORMALIZE: `parse` resolves them to the middle column, and the read-back reports
    /// that canonical name, which is what makes them aliases rather than a second vocabulary to maintain.
    /// Ordered rather than a dictionary because this list reaches help text and rejection messages, where
    /// hashed order would reshuffle between runs.
    static let aliases: [(name: String, position: HudPosition)] =
        [("top", .topCenter), ("bottom", .bottomCenter)]

    /// The placement a caller who omits `--position` gets. The ONE spelling of that default: the memberwise
    /// initializer, the lenient decoder, and the dispatcher all read it, so changing it is one edit.
    public static let defaultPosition = HudPosition.center

    /// Percent of the pane held clear at an edge the panel is anchored to, on EITHER axis; a `center` term
    /// ignores it on that axis, and a `sticky` spec holds none. The margin is held only while the panel is
    /// small enough to leave room — `OverlayPanelStyle` centers instead of overhanging the pane, so a panel
    /// that holds the margin and is at or above `HudLayout.maxSizePercent` ignores the anchor on that axis.
    public static let edgeMarginPercent = 10

    /// parse resolves a caller's spelling, aliases included. The ONE entry point for turning text into a
    /// position: the dispatcher, the CLI's local validation, and `init(from:)` all take it, so no path can
    /// accept a name another rejects.
    public static func parse(_ raw: String) -> HudPosition? {
        HudPosition(rawValue: raw) ?? aliases.first { $0.name == raw }?.position
    }

    /// Which row the anchor names.
    public var verticalBand: Band {
        switch self {
        case .topLeft, .topCenter, .topRight: return .leading
        case .centerLeft, .center, .centerRight: return .middle
        case .bottomLeft, .bottomCenter, .bottomRight: return .trailing
        }
    }

    /// Which column the anchor names.
    public var horizontalBand: Band {
        switch self {
        case .topLeft, .centerLeft, .bottomLeft: return .leading
        case .topCenter, .center, .bottomCenter: return .middle
        case .topRight, .centerRight, .bottomRight: return .trailing
        }
    }

    /// One axis' term of an anchor, so the two offsets are the same math over a different dimension. The app
    /// target's `OverlayPanelStyle` switches on it, which is why it crosses the module boundary.
    public enum Band: Sendable { case leading, middle, trailing }

    /// The canonical names pipe-joined — the prose form for docs and help naming what the anchors ARE.
    public static var validNamesList: String { validNames.joined(separator: "|") }

    /// The canonical names comma-joined.
    public static var validNamesPhrase: String { validNames.joined(separator: ", ") }

    /// Everything a caller may PASS, aliases included, pipe-joined: the control server's rejection message.
    /// It lists more than `validNamesList` because the aliases are accepted and are not canonical names — a
    /// rejection naming only the canonical set would refuse values the dispatcher takes, exactly as
    /// `HudSpinner.acceptedNamesList` covers `none`.
    public static var acceptedNamesList: String { acceptedNames.joined(separator: "|") }

    /// The same accepted set comma-joined — the prose form for `agtermctl --position` help and its local
    /// rejection, which must accept exactly what the socket does.
    public static var acceptedNamesPhrase: String { acceptedNames.joined(separator: ", ") }

    private static var validNames: [String] { allCases.map(\.rawValue) }
    private static var acceptedNames: [String] { validNames + aliases.map(\.name) }

    /// Decodes through `parse` rather than the synthesized raw-value initializer, so an alias survives a
    /// round trip through any coder and no decode path is stricter than the socket.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = HudPosition.parse(raw) else {
            throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(),
                                                   debugDescription: "unknown hud position: \(raw)")
        }
        self = parsed
    }
}

/// Terminal cell and pane dimensions the app measures for the sizing math. Double-backed, so no
/// CoreGraphics type crosses the module boundary.
public struct PaneMetrics: Equatable, Sendable {
    public let cellWidth: Double
    public let cellHeight: Double
    public let paneWidth: Double
    public let paneHeight: Double
    /// The terminal's own padding INSIDE the panel, per side: it holds no cells, so `panelGrid` owes it to
    /// the grid math. Zero is the honest default for a caller that does not know the configured padding.
    public let paddingWidth: Double
    public let paddingHeight: Double

    public init(cellWidth: Double, cellHeight: Double, paneWidth: Double, paneHeight: Double,
                paddingWidth: Double = 0, paddingHeight: Double = 0) {
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
        self.paneWidth = paneWidth
        self.paneHeight = paneHeight
        self.paddingWidth = paddingWidth
        self.paddingHeight = paddingHeight
    }
}

/// One deck pane host's bounds in its session detail coordinate space. Double-backed so the app can cache
/// live SwiftUI geometry without importing CoreGraphics into agtermCore.
public struct HudPaneFrame: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// The live deck frames emitted by the pane hosts. A preference reduction builds a fresh value for drawing;
/// `Session` also keeps the last non-empty frames so a hidden pane's HUD can still update its paint grid.
public struct HudPaneFrames: Equatable, Sendable {
    public var left: HudPaneFrame?
    public var right: HudPaneFrame?
    /// The session detail area, which a session-wide HUD is laid out in. Cached from the deck rather than
    /// read off the terminal views: zoom and the dashboard move those to another host.
    public var detail: HudPaneFrame?

    public init(left: HudPaneFrame? = nil, right: HudPaneFrame? = nil, detail: HudPaneFrame? = nil) {
        self.left = left
        self.right = right
        self.detail = detail
    }

    /// The scratch has none: nothing is anchored to it.
    public subscript(_ pane: OverlayPane) -> HudPaneFrame? {
        switch pane {
        case .left: left
        case .right: right
        case .scratch: nil
        }
    }

    public mutating func merge(_ other: HudPaneFrames) {
        if let left = other.left { self.left = left }
        if let right = other.right { self.right = right }
        if let detail = other.detail { self.detail = detail }
    }
}

/// The panel's share of the pane on each axis. The two are measured separately — a HUD is a couple of lines
/// of text, so one percent across both made every panel as tall as it was wide — and travel together from
/// `HudLayout.panelSize` through the store to the deck, so no layer can hold half a size.
public struct HudPanelSize: Equatable, Sendable {
    public let widthPercent: Int
    public let heightPercent: Int
    /// The height the panel is drawn and painted at, already capped; nil for an unmeasured pane, which
    /// falls back to `heightPercent`. Points rather than the percent because a percent of the pane grows
    /// the panel with the window while its text stays the same size.
    public let heightPoints: Double?

    public init(widthPercent: Int, heightPercent: Int, heightPoints: Double? = nil) {
        self.widthPercent = widthPercent
        self.heightPercent = heightPercent
        self.heightPoints = heightPoints
    }
}

/// Shared sizing and styled rows for native HUDs on macOS and iOS.
public enum HudLayout {
    /// Widest content line before wrapping; the frame padding sits outside it.
    public static let maxColumns = 60
    public static let maxSizePercent = 80
    public static let minSizePercent = 10

    /// Frame padding in cells, applied on both sides of the content.
    public static let horizontalPadding = 2
    static let verticalPadding = 1
    /// Cells the spinner glyph and its trailing space claim, so turning the spinner on cannot rewrap text.
    public static let spinnerWidth = 2
    /// in points
    public static let cornerRadius = 8.0
    public static let borderOpacity = 0.30

    /// clampSizePercent bounds a width into the range a panel holding its edge margin may take. The maximum
    /// is the invariant `OverlayHudError.fullResize` states for `--full`, one layer down: a HUD is a message
    /// ABOUT a session and must never cover it. Every path sizing a live HUD takes `clampSizePercent(_:for:)`
    /// instead, since a sticky spec may take more. Height takes no caller override at all — `heightPercent`
    /// owns why.
    public static func clampSizePercent(_ requested: Int) -> Int {
        min(max(requested, minSizePercent), maxSizePercent)
    }

    /// The widest `spec`'s panel may be. A sticky panel off center owes no edge margin, so nothing is left
    /// for the two margins `maxSizePercent` reserves and it may span the pane.
    static func maxWidthPercent(for spec: HudSpec) -> Int {
        spec.sticky && spec.position != .center ? 100 : maxSizePercent
    }

    /// clampSizePercent bounds a width for `spec`'s own panel, which is what every path sizing a live HUD
    /// takes. The read-back reports the clamped value, so a caller sees what the panel actually took.
    static func clampSizePercent(_ requested: Int, for spec: HudSpec) -> Int {
        min(max(requested, minSizePercent), maxWidthPercent(for: spec))
    }

    /// Blank rows above and below the text: one each for a framed panel, none for a frameless one.
    public static func verticalPadding(for spec: HudSpec) -> Int { spec.frame ? verticalPadding : 0 }

    /// box returns the cell box the panel needs for `spec`: the wrapped content plus the frame padding. It
    /// decides how BIG the panel is (through `widthPercent` and `heightPercent`); `panelGrid` decides where
    /// the text sits inside the panel that decision produced. Measured in `cellCount`'s unit.
    public static func box(for spec: HudSpec, wrapColumns: Int = maxColumns) -> (columns: Int, rows: Int) {
        let widths = contentRows(for: spec, columns: wrapColumns).map(HudMarkdown.width)
        let content = max((widths.max() ?? 0) + (spec.spinner != nil ? spinnerWidth : 0), 1)
        return (columns: content + horizontalPadding * 2,
                rows: max(widths.count, spec.reservedRows, 1) + verticalPadding(for: spec) * 2)
    }

    /// panelSize is the ONE place the two axes are decided together: the caller's `--size-percent` reaches
    /// the width alone, the height is always measured, and both come off a single `box` so they describe the
    /// same message. Every caller takes this rather than the two halves.
    public static func panelSize(for spec: HudSpec, pane: PaneMetrics) -> HudPanelSize {
        let box = box(for: spec, wrapColumns: wrapColumns(for: spec, pane: pane))
        let width = spec.sizePercent ?? widthPercent(box: box, pane: pane, maxPercent: maxWidthPercent(for: spec))
        return HudPanelSize(widthPercent: width, heightPercent: heightPercent(box: box, pane: pane),
                            heightPoints: heightPoints(box: box, pane: pane))
    }

    /// Wrap at the widest allowed panel or the caller’s explicit width before measuring height.
    static func wrapColumns(for spec: HudSpec, pane: PaneMetrics) -> Int {
        let widest = HudPanelSize(widthPercent: spec.sizePercent.map { clampSizePercent($0, for: spec) }
                                      ?? maxWidthPercent(for: spec),
                                  heightPercent: maxSizePercent)
        guard let grid = panelGrid(size: widest, pane: pane) else { return maxColumns }
        return wrapLimit(textColumns(in: grid.columns, for: spec), for: spec)
    }

    /// The clip limit uses the full grid. Only wrappable text observes the auto-size line length.
    static func textColumns(in columns: Int, for spec: HudSpec) -> Int {
        max(columns - horizontalPadding * 2 - (spec.spinner != nil ? spinnerWidth : 0), 1)
    }

    private static func wrapLimit(_ columns: Int, for spec: HudSpec) -> Int {
        spec.sizePercent == nil ? min(columns, maxColumns) : columns
    }

    public static func progressRows(for spec: HudSpec, pane: PaneMetrics) -> Int {
        contentRows(for: spec, columns: wrapColumns(for: spec, pane: pane)).count
    }

    /// widthPercent returns the share of the pane's WIDTH the panel takes: the box's columns plus the
    /// terminal's own padding, clamped into `minSizePercent...maxPercent`. A pane with no measured width
    /// resolves to `maxPercent`: nothing is known to fit, so the panel takes the most room allowed.
    public static func widthPercent(box: (columns: Int, rows: Int), pane: PaneMetrics,
                                    maxPercent: Int = maxSizePercent) -> Int {
        let needed = Double(max(box.columns, 0)) * pane.cellWidth + pane.paddingWidth * 2
        let measured = percent(needed, of: pane.paneWidth) ?? maxPercent
        return min(max(measured, minSizePercent), maxPercent)
    }

    /// heightPercent returns the share of the pane's HEIGHT the panel takes, and it is measured from the
    /// CONTENT alone — the box's rows plus the terminal's padding — never from a caller's `--size-percent`.
    /// A HUD is a message of two or three lines, so a caller-set height can only strand it in an empty box;
    /// the width is the one dimension worth overriding.
    ///
    /// Unlike the width this has NO minimum floor: the box already carries `verticalPadding` on both sides,
    /// so the smallest panel is as tall as its content and no taller. `minSizePercent` on this axis is
    /// exactly the square panel this split exists to remove. An unmeasured pane falls back to that floor
    /// rather than the width's maximum, for the same reason — 80% of a pane is a cover, not a message.
    public static func heightPercent(box: (columns: Int, rows: Int), pane: PaneMetrics) -> Int {
        let needed = Double(max(box.rows, 0)) * pane.cellHeight + pane.paddingHeight * 2
        guard let measured = percent(needed, of: pane.paneHeight) else { return minSizePercent }
        return min(max(measured, 1), maxSizePercent)
    }

    /// heightPoints is the same need in points, under the same cap, and is what the panel is laid out and
    /// painted at. Nil for an unmeasured pane.
    public static func heightPoints(box: (columns: Int, rows: Int), pane: PaneMetrics) -> Double? {
        guard pane.paneHeight > 0, pane.cellHeight > 0 else { return nil }
        let needed = Double(max(box.rows, 0)) * pane.cellHeight + pane.paddingHeight * 2
        return min(needed, pane.paneHeight * Double(maxSizePercent) / 100)
    }

    /// panelGrid returns the cell grid the PANEL ITSELF gets: its width percent of the pane and its height
    /// in points, each less the terminal's padding, over one cell. The percent stands in for the height only
    /// when no points were measured. An unmeasured pane has no grid yet.
    public static func panelGrid(size: HudPanelSize, pane: PaneMetrics) -> (columns: Int, rows: Int)? {
        guard pane.cellWidth > 0, pane.cellHeight > 0, pane.paneWidth > 0, pane.paneHeight > 0 else { return nil }
        let width = pane.paneWidth * Double(size.widthPercent) / 100
        let height = size.heightPoints ?? pane.paneHeight * Double(size.heightPercent) / 100
        let grid = panelGrid(width: width, height: height, pane: pane)
        return grid.columns > 0 && grid.rows > 0 ? grid : nil
    }

    private static func panelGrid(width: Double, height: Double, pane: PaneMetrics) -> (columns: Int, rows: Int) {
        let columns = Int((width - pane.paddingWidth * 2) / pane.cellWidth)
        let rows = Int((height - pane.paddingHeight * 2) / pane.cellHeight + 0.001)
        return (columns, rows)
    }

    /// The desktop host has already applied the panel's size and placement.
    public static func nativeRows(for spec: HudSpec, panel: PaneMetrics) -> [[HudMarkdown.Run]] {
        guard panel.cellWidth > 0, panel.cellHeight > 0 else { return [] }
        let grid = panelGrid(width: panel.paneWidth, height: panel.paneHeight, pane: panel)
        return nativeRows(for: spec, columns: textColumns(in: grid.columns, for: spec), rows: grid.rows)
    }

    /// Measure the panel and lay out its visible text using the same cell grid.
    public static func nativeLayout(for spec: HudSpec, pane: PaneMetrics)
        -> (widthPercent: Int, textColumns: Int, rows: [[HudMarkdown.Run]]) {
        let spec = spec.withSizePercent(spec.sizePercent.map { clampSizePercent($0, for: spec) })
        let size = panelSize(for: spec, pane: pane)
        let grid = panelGrid(size: size, pane: pane) ?? box(for: spec)
        let columns = textColumns(in: grid.columns, for: spec)
        return (size.widthPercent, columns, nativeRows(for: spec, columns: columns, rows: grid.rows))
    }

    static func nativeRows(for spec: HudSpec, columns: Int, rows: Int) -> [[HudMarkdown.Run]] {
        let capacity = max(rows - verticalPadding(for: spec) * 2, 1)
        let content = contentRows(for: spec, columns: wrapLimit(columns, for: spec))
        var visible = HudMarkdown.fitted(content, columns: columns, rows: capacity)
        // Pad below the message to keep the first baseline still when a shorter stage replaces it.
        while visible.count < min(capacity, spec.reservedRows) { visible.append([]) }
        return visible
    }

    private static func contentRows(for spec: HudSpec, columns: Int) -> [[HudMarkdown.Run]] {
        let width = spec.markdown ? columns : min(columns, maxColumns)
        let message = spec.markdown ? HudMarkdown.rows(HudMarkdown.lines(spec.message), width: width)
            : plainRows(spec.message, columns: width, style: [])
        guard let detail = spec.detail else { return message }
        let rows = plainRows(detail, columns: width, style: .dim)
        return rows.isEmpty ? message : message + [[]] + rows
    }

    private static func plainRows(_ text: String, columns: Int, style: HudMarkdown.Style) -> [[HudMarkdown.Run]] {
        let lines = text.precomposedStringWithCanonicalMapping.split(separator: "\n").compactMap { paragraph -> HudMarkdown.Line? in
            let content = paragraph.split(separator: " ").joined(separator: " ")
            guard !content.isEmpty else { return nil }
            return HudMarkdown.Line(lead: "", hang: "", runs: [HudMarkdown.Run(text: content, style: style)])
        }
        return HudMarkdown.rows(lines, width: columns)
    }

    /// Approximate monospaced advances with Unicode scalars, as for Markdown wrapping.
    static func cellCount(_ text: String) -> Int { text.unicodeScalars.count }

    /// textLength measures `HudSpec.maxTextLength`'s cap in the SAME unit and on the same precomposed form
    /// the native panel lays out, so the cap bounds what the panel actually has to fit.
    static func textLength(_ text: String) -> Int {
        cellCount(text.precomposedStringWithCanonicalMapping)
    }

    /// `size` as a whole percent of `available`, rounding UP so a panel never lands a cell short of its
    /// content. Nil when the pane is unmeasured; each axis picks its own fallback for that.
    private static func percent(_ size: Double, of available: Double) -> Int? {
        guard available > 0 else { return nil }
        return Int((size / available * 100).rounded(.up))
    }
}
