import agtermCore
import Foundation
import GhosttyVt

/// VTCell is one drawable cell: its text, resolved colors and the attributes the canvas draws.
struct VTCell: Equatable, Sendable {
    var text: String
    var fg: UInt32?
    var bg: UInt32?
    var bold = false
    var italic = false
    var faint = false
    var inverse = false
    var underline = false
    var invisible = false
    /// blended marks matching explicit foreground and background colors, exempt from contrast adjustment.
    var blended = false
    /// wide covers two columns; spacer is the tail column a wide glyph owns, drawn as nothing.
    var wide = false
    var spacer = false
    /// filler is the last column of a row whose next glyph was too wide for it and wrapped.
    var filler = false
}

/// VTFrame is the viewport as drawn: cells by row, soft wraps, default colors and the cursor.
struct VTFrame: Equatable, Sendable {
    struct Cursor: Equatable, Sendable {
        /// Shape is the host's cursor-style unless a program set one with DECSCUSR.
        enum Shape: Sendable { case block, hollow, bar, underline }

        let x: Int
        let y: Int
        var shape: Shape = .block
        /// color is the cursor color a program or the host set; nil draws it in the foreground.
        var color: UInt32?
        var blinking = false
    }

    var cols: Int
    var rows: Int
    var cells: [[VTCell]]
    /// wraps[y] is true when row y soft-wraps into the next one.
    var wraps: [Bool]
    var foreground: UInt32
    var background: UInt32
    /// readable has the canvas raise text too close to its background's color.
    var readable = false
    var cursor: Cursor?
    /// above and below are the rows just outside the viewport, there only while history has them.
    var above: [VTCell]?
    var below: [VTCell]?
    /// ids name every row from `above` to `below` in order; a row keeps its id while it moves.
    var ids: [VTRowID] = []
    var images: [VTImage] = []
}

struct VTRowID: Hashable, Sendable {
    let low: UInt64
    let high: UInt64
}

enum ScrollRoute: Equatable, Sendable {
    case wheel, arrows, local
}

/// PaneKey is a key the phone sends that is not plain text.
enum PaneKey: Equatable, Sendable {
    case enter, backspace, escape, tab, shiftTab
    case up, down, left, right
    /// ctrl is a control chord with a printable ASCII character, keyed as on a US keyboard.
    case ctrl(Character)
}

/// VTerminal is one libghostty-vt terminal, the parser the Mac's Ghostty runs, and its render state. It is used from
/// one thread; its callbacks fire synchronously inside `feed`.
final class VTerminal {
    /// onReply gets what the terminal writes back (device attributes, mode reports); nil sends nothing.
    var onReply: ((Data) -> Void)? {
        didSet { installReplies() }
    }
    /// onTitle gets every title the stream sets, in parse order, so two in one chunk arrive as two calls.
    var onTitle: ((String) -> Void)?
    var readable = false
    private(set) var cols: Int
    private(set) var rows: Int

    private var terminal: GhosttyTerminal?
    private var renderState: GhosttyRenderState?
    private var rowIterator: GhosttyRenderStateRowIterator?
    private var rowCells: GhosttyRenderStateRowCells?
    private var encoder: GhosttyKeyEncoder?
    private var mouse: GhosttyMouseEncoder?
    private let images: TerminalImages
    // the cursor defaults `apply` last set, nil being libghostty-vt's built-in one
    private var cursorDefaults: (style: GhosttyTerminalCursorStyle?, blink: Bool?) = (nil, nil)
    // the one cell size a program learns, from resize and size reports; wheel positions use it so a pixel report (1016) is the
    // touched cell
    private static let cellPixels = (width: 8, height: 16)

    init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        ghostty_terminal_new(nil, &terminal, UInt16(cols), UInt16(rows))
        images = TerminalImages(terminal)
        // a new terminal has no cell size, and without one no image has a place
        ghostty_terminal_resize(terminal, UInt16(cols), UInt16(rows), UInt32(Self.cellPixels.width), UInt32(Self.cellPixels.height))
        ghostty_render_state_new(nil, &renderState)
        // a drag moves the drawing by part of a row, which shows a slice of the row beyond either edge
        var overscan = GhosttyRenderStateOverscan(above: 1, below: 1)
        ghostty_render_state_set(renderState, GHOSTTY_RENDER_STATE_OPTION_OVERSCAN, &overscan)
        ghostty_render_state_row_iterator_new(nil, &rowIterator)
        ghostty_render_state_row_cells_new(nil, &rowCells)
        ghostty_key_encoder_new(nil, &encoder)
        ghostty_mouse_encoder_new(nil, &mouse)
        // the Mac's Ghostty clusters graphemes; off, a skin tone or a flag splits over cells and shifts later columns
        var cluster = GhosttyTerminalModeConfig()
        cluster.mode = ghostty_mode_new(2027, false)
        cluster.value = true
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_MODE_DEFAULT, &cluster)
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(self).toOpaque())
        let titled: GhosttyTerminalTitleChangedFn = { terminal, userdata in
            guard let userdata else { return }
            let me = Unmanaged<VTerminal>.fromOpaque(userdata).takeUnretainedValue()
            var title = GhosttyString()
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_TITLE, &title) == GHOSTTY_SUCCESS else { return }
            // the string is borrowed until the next mutating call, so it is copied here, inside the callback
            me.onTitle?(title.ptr.map { String(decoding: UnsafeBufferPointer(start: $0, count: title.len), as: UTF8.self) } ?? "")
        }
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_TITLE_CHANGED, unsafeBitCast(titled, to: UnsafeRawPointer.self))
        let sized: GhosttyTerminalSizeFn = { _, userdata, size in
            guard let userdata, let size else { return false }
            let me = Unmanaged<VTerminal>.fromOpaque(userdata).takeUnretainedValue()
            size.pointee = GhosttySizeReportSize(rows: UInt16(me.rows), columns: UInt16(me.cols), cell_width: UInt32(VTerminal.cellPixels.width),
                                                 cell_height: UInt32(VTerminal.cellPixels.height))
            return true
        }
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SIZE, unsafeBitCast(sized, to: UnsafeRawPointer.self))
    }

    deinit {
        ghostty_mouse_encoder_free(mouse)
        ghostty_key_encoder_free(encoder)
        ghostty_render_state_row_cells_free(rowCells)
        ghostty_render_state_row_iterator_free(rowIterator)
        ghostty_render_state_free(renderState)
        ghostty_terminal_free(terminal)
    }

    /// feed can detect content that a later sequence in the same read clears, while the old buffer is still available.
    @discardableResult
    func feed(_ data: Data, checkingForContent: Bool = false, onAlternate: (() -> Void)? = nil) -> Bool {
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard let base = bytes.baseAddress else { return false }
            var start = 0
            var hasContent = false
            var checkAlternate = onAlternate != nil
            if checkingForContent || checkAlternate {
                for (index, byte) in bytes.enumerated() {
                    // let the VT parse the bytes. A new escape can erase content or switch screens.
                    if checkingForContent, !hasContent, byte == 0x1b || byte == 0x9b || byte == 0x9f,
                       !Self.startsSGR(in: bytes, at: index) {
                        if index > start { ghostty_terminal_vt_write(terminal, base + start, index - start) }
                        start = index
                        hasContent = !isBlank
                    }
                    // the VT decides which 'h' completes a DECSET.
                    if checkAlternate, byte == 0x68 {
                        ghostty_terminal_vt_write(terminal, base + start, index + 1 - start)
                        start = index + 1
                        if alternateScreen {
                            onAlternate?()
                            checkAlternate = false
                        }
                    }
                    if !checkAlternate, !checkingForContent || hasContent { break }
                }
            }
            if start < bytes.count { ghostty_terminal_vt_write(terminal, base + start, bytes.count - start) }
            return checkingForContent && (hasContent || !isBlank)
        }
    }

    // complete style sequences cannot clear cells or switch screens.
    private static func startsSGR(in bytes: UnsafeBufferPointer<UInt8>, at index: Int) -> Bool {
        var next = index + 1
        if bytes[index] == 0x1b {
            guard next < bytes.count, bytes[next] == 0x5b else { return false }
            next += 1
        } else if bytes[index] != 0x9b {
            return false
        }
        while next < bytes.count, (0x30...0x3f).contains(bytes[next]) { next += 1 }
        return next < bytes.count && bytes[next] == 0x6d
    }

    func resize(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        selection = nil
        ghostty_terminal_resize(terminal, UInt16(cols), UInt16(rows), UInt32(Self.cellPixels.width), UInt32(Self.cellPixels.height))
    }

    /// selection is kept on its cells as rows move, and reads nil while either end is outside the viewport or after a resize.
    var selection: TerminalSelection? {
        get {
            var range = GhosttySelection()
            range.size = MemoryLayout<GhosttySelection>.size
            guard ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SELECTION, &range) == GHOSTTY_SUCCESS,
                  let anchor = point(of: range.start), let end = point(of: range.end) else { return nil }
            return TerminalSelection(anchor: anchor, end: end)
        }
        set {
            guard let newValue, let start = ref(GHOSTTY_POINT_TAG_VIEWPORT, row: newValue.anchor.y, x: newValue.anchor.x),
                  let end = ref(GHOSTTY_POINT_TAG_VIEWPORT, row: newValue.end.y, x: newValue.end.x) else {
                ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, nil)
                return
            }
            var range = GhosttySelection()
            range.size = MemoryLayout<GhosttySelection>.size
            range.start = start
            range.end = end
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_SELECTION, &range)
        }
    }

    /// word is the word at a viewport cell by Ghostty's default boundaries, less any part outside the viewport; nil on an empty cell.
    func word(at cell: TerminalSelection.Point) -> TerminalSelection? {
        guard let ref = ref(GHOSTTY_POINT_TAG_VIEWPORT, row: cell.y, x: cell.x) else { return nil }
        var options = GhosttyTerminalSelectWordOptions()
        options.size = MemoryLayout<GhosttyTerminalSelectWordOptions>.size
        options.ref = ref
        var word = GhosttySelection()
        word.size = MemoryLayout<GhosttySelection>.size
        guard ghostty_terminal_select_word(terminal, &options, &word) == GHOSTTY_SUCCESS else { return nil }
        return TerminalSelection(anchor: point(of: word.start) ?? .init(x: 0, y: 0),
                                 end: point(of: word.end) ?? .init(x: cols - 1, y: rows - 1))
    }

    private func point(of ref: GhosttyGridRef) -> TerminalSelection.Point? {
        var ref = ref
        var point = GhosttyPointCoordinate()
        guard ghostty_terminal_point_from_grid_ref(terminal, &ref, GHOSTTY_POINT_TAG_VIEWPORT, &point) == GHOSTTY_SUCCESS,
              Int(point.y) < rows else { return nil }
        return TerminalSelection.Point(x: Int(point.x), y: Int(point.y))
    }

    /// scroll moves the viewport by `delta` rows; negative scrolls back into history.
    func scroll(_ delta: Int) {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_SCROLL_VIEWPORT_DELTA
        behavior.value.delta = delta
        ghostty_terminal_scroll_viewport(terminal, behavior)
    }

    var history: (above: Bool, below: Bool) {
        var bar = GhosttyTerminalScrollbar()
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar)
        return (bar.offset > 0, bar.offset + bar.len < bar.total)
    }

    /// totalRows counts the screen and its history.
    var totalRows: Int {
        var bar = GhosttyTerminalScrollbar()
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar)
        return Int(bar.total)
    }

    /// isBlank means no text or placed image, even if an empty screen has scrolled.
    var isBlank: Bool {
        let visible = frame()
        guard visible.images.isEmpty, visible.cells.allSatisfy({ $0.allSatisfy(\.text.isEmpty) }) else { return false }
        let total = totalRows
        guard total > rows else { return true }
        return !images.hasPlacement(in: terminal) && !hasContentOutsideViewport(total)
    }

    private func hasContentOutsideViewport(_ total: Int) -> Bool {
        var scrollbar = GhosttyTerminalScrollbar()
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &scrollbar)
        let viewport = Int(scrollbar.offset)..<Int(scrollbar.offset + scrollbar.len)
        var checked = viewport
        for y in 0..<total where !viewport.contains(y) {
            guard var position = ref(GHOSTTY_POINT_TAG_SCREEN, row: y) else { continue }
            for x in 0..<cols {
                position.x = UInt16(x)
                var cell: GhosttyCell = 0
                var scalar: UInt32 = 0
                ghostty_grid_ref_cell(&position, &cell)
                ghostty_cell_get(cell, GHOSTTY_CELL_DATA_CODEPOINT, &scalar)
                guard scalar != 0 else { continue }
                if scalar != TerminalImages.placeholder { return true }
                guard !checked.contains(y) else { continue }
                let top = min(y, total - viewport.count)
                let delta = top - viewport.lowerBound
                scroll(delta)
                let placed = !frame().images.isEmpty
                scroll(-delta)
                if placed { return true }
                checked = top..<(top + viewport.count)
            }
        }
        return false
    }

    func scrollToBottom() {
        var behavior = GhosttyTerminalScrollViewport()
        behavior.tag = GHOSTTY_SCROLL_VIEWPORT_BOTTOM
        ghostty_terminal_scroll_viewport(terminal, behavior)
    }

    /// hyperlink is the address a program attached to a viewport cell with OSC 8.
    func hyperlink(at cell: TerminalSelection.Point) -> String? {
        guard var ref = ref(GHOSTTY_POINT_TAG_VIEWPORT, row: cell.y, x: cell.x) else { return nil }
        var length = 0
        guard ghostty_grid_ref_hyperlink_uri(&ref, nil, 0, &length) == GHOSTTY_OUT_OF_SPACE, length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        guard ghostty_grid_ref_hyperlink_uri(&ref, &bytes, length, &length) == GHOSTTY_SUCCESS else { return nil }
        return String(decoding: bytes.prefix(length), as: UTF8.self)
    }

    /// WrappedLine is one soft-wrapped line, its rows numbered from the viewport's top even when off screen.
    struct WrappedLine {
        struct Cell {
            let point: TerminalSelection.Point
            let wide: Bool
            let text: String
        }

        var cells: [Cell] = []
        /// cut is a line that may go on past its last row here: a program that moves rows, or scrolls the next one away,
        /// clears their wrap, so any last row full to its end counts.
        var cut = false
    }

    // more rows than any address takes
    private static let longestLine = 200

    func wrappedLine(through y: Int) -> WrappedLine {
        var bar = GhosttyTerminalScrollbar()
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_SCROLLBAR, &bar)
        let (top, total) = (Int(bar.offset), Int(bar.total))
        var row = top + y
        while row > 0, top + y - row < Self.longestLine, wraps(row - 1) { row -= 1 }
        var line = WrappedLine()
        while true {
            append(row, at: row - top, to: &line)
            guard wraps(row) else {
                line.cut = line.cells.last?.text != " "
                return line
            }
            row += 1
            guard row < total, row - top - y < Self.longestLine else {
                line.cut = true
                return line
            }
        }
    }

    private func wraps(_ row: Int) -> Bool {
        guard var ref = ref(GHOSTTY_POINT_TAG_SCREEN, row: row) else { return false }
        var raw: GhosttyRow = 0
        var wrap = false
        ghostty_grid_ref_row(&ref, &raw)
        ghostty_row_get(raw, GHOSTTY_ROW_DATA_WRAP, &wrap)
        return wrap
    }

    private func append(_ row: Int, at y: Int, to line: inout WrappedLine) {
        guard var ref = ref(GHOSTTY_POINT_TAG_SCREEN, row: row) else { return }
        var codepoints = [UInt32](repeating: 0, count: 32)
        for x in 0..<cols {
            ref.x = UInt16(x)
            var raw: GhosttyCell = 0
            var wide = GHOSTTY_CELL_WIDE_NARROW
            ghostty_grid_ref_cell(&ref, &raw)
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
            if wide == GHOSTTY_CELL_WIDE_SPACER_TAIL || wide == GHOSTTY_CELL_WIDE_SPACER_HEAD { continue }
            var count = 0
            let read = ghostty_grid_ref_graphemes(&ref, &codepoints, codepoints.count, &count) == GHOSTTY_SUCCESS && count > 0
            let text = read ? String(String.UnicodeScalarView(codepoints[..<count].compactMap(Unicode.Scalar.init))) : " "
            line.cells.append(.init(point: .init(x: x, y: y), wide: wide == GHOSTTY_CELL_WIDE_WIDE, text: text))
        }
    }

    private func ref(_ tag: GhosttyPointTag, row: Int, x: Int = 0) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = tag
        point.value.coordinate.x = UInt16(x)
        point.value.coordinate.y = UInt32(row)
        var ref = GhosttyGridRef()
        ref.size = MemoryLayout<GhosttyGridRef>.size
        return ghostty_terminal_grid_ref(terminal, point, &ref) == GHOSTTY_SUCCESS ? ref : nil
    }

    var bracketedPaste: Bool { mode(2004) }

    var alternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    /// scrollRoute is where a drag goes, as the Mac's Ghostty routes a wheel: mouse reports to a tracking program, arrow
    /// keys to a full-screen program asking for them (mode 1007), otherwise the local viewport.
    var scrollRoute: ScrollRoute {
        var tracking = false
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MOUSE_TRACKING, &tracking)
        if tracking { return .wheel }
        return alternateScreen && mode(1007) ? .arrows : .local
    }

    /// scrollInput gives what a drag of `delta` rows sends the program: nil for a local scroll, and empty data when the
    /// program owns the drag but its mode reports nothing.
    func scrollInput(_ delta: Int, at cell: TerminalSelection.Point) -> Data? {
        switch scrollRoute {
        case .wheel: Data(repeatElement(wheel(up: delta < 0, at: cell), count: abs(delta)).joined())
        case .arrows: Data(repeatElement(encode(delta < 0 ? .up : .down), count: abs(delta)).joined())
        case .local: nil
        }
    }

    private func wheel(up: Bool, at cell: TerminalSelection.Point) -> Data {
        let (width, height) = Self.cellPixels
        var size = GhosttyMouseEncoderSize()
        size.size = MemoryLayout<GhosttyMouseEncoderSize>.size
        size.screen_width = UInt32(cols * width)
        size.screen_height = UInt32(rows * height)
        size.cell_width = UInt32(width)
        size.cell_height = UInt32(height)
        ghostty_mouse_encoder_setopt_from_terminal(mouse, terminal)
        ghostty_mouse_encoder_setopt(mouse, GHOSTTY_MOUSE_ENCODER_OPT_SIZE, &size)
        var event: GhosttyMouseEvent?
        ghostty_mouse_event_new(nil, &event)
        defer { ghostty_mouse_event_free(event) }
        ghostty_mouse_event_set_action(event, GHOSTTY_MOUSE_ACTION_PRESS)
        ghostty_mouse_event_set_button(event, up ? GHOSTTY_MOUSE_BUTTON_FOUR : GHOSTTY_MOUSE_BUTTON_FIVE)
        ghostty_mouse_event_set_position(event, GhosttyMousePosition(x: Float(cell.x * width + width / 2),
                                                                     y: Float(cell.y * height + height / 2)))
        var buffer = [CChar](repeating: 0, count: 64)
        var written = 0
        guard ghostty_mouse_encoder_encode(mouse, event, &buffer, buffer.count, &written) == GHOSTTY_SUCCESS else { return Data() }
        return Data(buffer[0..<written].map { UInt8(bitPattern: $0) })
    }

    private func mode(_ number: UInt16) -> Bool {
        var query = GhosttyTerminalModeConfig()
        query.mode = ghostty_mode_new(number, false)
        ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_MODE, &query)
        return query.value
    }

    /// encode gives the bytes the terminal's current modes ask for, the way the Mac's Ghostty encodes the same key.
    func encode(_ key: PaneKey, ctrl: Bool = false) -> Data {
        guard let press = Self.event(key) else { return Data() }
        var event: GhosttyKeyEvent?
        ghostty_key_event_new(nil, &event)
        defer { ghostty_key_event_free(event) }
        ghostty_key_event_set_action(event, GHOSTTY_KEY_ACTION_PRESS)
        ghostty_key_event_set_key(event, press.code)
        ghostty_key_event_set_mods(event, press.mods | (ctrl ? GhosttyMods(GHOSTTY_MODS_CTRL) : 0))
        ghostty_key_encoder_setopt_from_terminal(encoder, terminal)
        guard let text = press.text, let unshifted = press.unshifted else { return encode(event) }
        ghostty_key_event_set_unshifted_codepoint(event, unshifted.value)
        // the event borrows the text, so it is encoded while the C string is alive
        return text.withCString { utf8 in
            ghostty_key_event_set_utf8(event, utf8, text.utf8.count)
            return encode(event)
        }
    }

    private func encode(_ event: GhosttyKeyEvent?) -> Data {
        var buffer = [CChar](repeating: 0, count: 64)
        var written = 0
        guard ghostty_key_encoder_encode(encoder, event, &buffer, buffer.count, &written) == GHOSTTY_SUCCESS else { return Data() }
        return Data(buffer[0..<written].map { UInt8(bitPattern: $0) })
    }

    private struct KeyPress {
        let code: GhosttyKey
        var mods: GhosttyMods = 0
        var text: String?
        var unshifted: Unicode.Scalar?
    }

    private static func event(_ key: PaneKey) -> KeyPress? {
        switch key {
        case .enter: return KeyPress(code: GHOSTTY_KEY_ENTER)
        case .backspace: return KeyPress(code: GHOSTTY_KEY_BACKSPACE)
        case .escape: return KeyPress(code: GHOSTTY_KEY_ESCAPE)
        case .tab: return KeyPress(code: GHOSTTY_KEY_TAB)
        case .shiftTab: return KeyPress(code: GHOSTTY_KEY_TAB, mods: GhosttyMods(GHOSTTY_MODS_SHIFT))
        case .up: return KeyPress(code: GHOSTTY_KEY_ARROW_UP)
        case .down: return KeyPress(code: GHOSTTY_KEY_ARROW_DOWN)
        case .left: return KeyPress(code: GHOSTTY_KEY_ARROW_LEFT)
        case .right: return KeyPress(code: GHOSTTY_KEY_ARROW_RIGHT)
        case .ctrl(let character):
            // a letter chords unshifted whatever its case, as ctrl+C does on the Mac; ctrl+shift+C is a different key there
            let typed = character.isLetter ? Character(character.lowercased()) : character
            guard let place = usKeys[typed], let unshifted = place.base.unicodeScalars.first else { return nil }
            let shift = place.base != typed ? GhosttyMods(GHOSTTY_MODS_SHIFT) : 0
            return KeyPress(code: place.code, mods: GhosttyMods(GHOSTTY_MODS_CTRL) | shift, text: String(typed), unshifted: unshifted)
        }
    }

    private static let usKeys: [Character: (code: GhosttyKey, base: Character)] = {
        var keys: [Character: (code: GhosttyKey, base: Character)] = [" ": (GHOSTTY_KEY_SPACE, " ")]
        for (offset, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
            keys[letter] = (GhosttyKey(rawValue: GHOSTTY_KEY_A.rawValue + GhosttyKey.RawValue(offset)), letter)
        }
        for (offset, (digit, shifted)) in zip("0123456789", ")!@#$%^&*(").enumerated() {
            let code = GhosttyKey(rawValue: GHOSTTY_KEY_DIGIT_0.rawValue + GhosttyKey.RawValue(offset))
            keys[digit] = (code, digit)
            keys[shifted] = (code, digit)
        }
        let symbols: [(GhosttyKey, Character, Character)] = [
            (GHOSTTY_KEY_BACKQUOTE, "`", "~"), (GHOSTTY_KEY_MINUS, "-", "_"), (GHOSTTY_KEY_EQUAL, "=", "+"),
            (GHOSTTY_KEY_BRACKET_LEFT, "[", "{"), (GHOSTTY_KEY_BRACKET_RIGHT, "]", "}"), (GHOSTTY_KEY_BACKSLASH, "\\", "|"),
            (GHOSTTY_KEY_SEMICOLON, ";", ":"), (GHOSTTY_KEY_QUOTE, "'", "\""), (GHOSTTY_KEY_COMMA, ",", "<"),
            (GHOSTTY_KEY_PERIOD, ".", ">"), (GHOSTTY_KEY_SLASH, "/", "?")
        ]
        for (code, base, shifted) in symbols {
            keys[base] = (code, base)
            keys[shifted] = (code, base)
        }
        return keys
    }()

    /// paste gives the bytes for pasted text, bracketed when the program asked for it, or nil for text that would run
    /// as typed lines: a line break outside a bracketed paste is the Return the user did not press.
    func paste(_ text: String) -> Data? {
        let bracketed = bracketedPaste
        guard bracketed || !text.contains(where: \.isNewline) else { return nil }
        var input = Array(text.utf8CString.dropLast())
        var size = 0
        ghostty_paste_encode(&input, input.count, bracketed, nil, 0, &size)
        var output = [CChar](repeating: 0, count: max(size, 1))
        guard ghostty_paste_encode(&input, input.count, bracketed, &output, output.count, &size) == GHOSTTY_SUCCESS else { return nil }
        return Data(output[0..<size].map { UInt8(bitPattern: $0) })
    }

    /// apply makes the host's look this terminal's defaults, so a program's own colors and DECSCUSR still win; nil, a
    /// field missing or a value that does not parse keeps libghostty-vt's built-in default for it. An unset blink is
    /// set on, because the Mac's Ghostty blinks by default and libghostty-vt does not.
    func apply(_ look: PresentationAppearance?) {
        func set(_ option: GhosttyTerminalOption, _ value: String?) {
            guard var color = value.flatMap(Self.parse) else {
                ghostty_terminal_set(terminal, option, nil)
                return
            }
            ghostty_terminal_set(terminal, option, &color)
        }
        set(GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND, look?.foreground)
        set(GHOSTTY_TERMINAL_OPT_COLOR_BACKGROUND, look?.background)
        set(GHOSTTY_TERMINAL_OPT_COLOR_CURSOR, look?.cursor)
        if let colors = look?.palette, !colors.isEmpty {
            var palette = [GhosttyColorRgb](repeating: GhosttyColorRgb(), count: 256)
            ghostty_color_palette_default(&palette)
            for (index, color) in colors.prefix(16).enumerated() {
                if let parsed = Self.parse(color) { palette[index] = parsed }
            }
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, &palette)
        } else {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_COLOR_PALETTE, nil)
        }
        // either setter re-selects the default cursor, which also undoes a program's DEC mode 12, so only a change sets them
        let cursor = (style: look?.cursorStyle.flatMap { Self.cursorStyles[$0] }, blink: look.map { $0.cursorBlink ?? true })
        guard cursor.style != cursorDefaults.style || cursor.blink != cursorDefaults.blink else { return }
        cursorDefaults = cursor
        if var style = cursor.style {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE, &style)
        } else {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE, nil)
        }
        if var blink = cursor.blink {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, &blink)
        } else {
            ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_BLINK, nil)
        }
    }

    private static let cursorStyles: [String: GhosttyTerminalCursorStyle] = [
        "block": GHOSTTY_TERMINAL_CURSOR_STYLE_BLOCK, "bar": GHOSTTY_TERMINAL_CURSOR_STYLE_BAR,
        "underline": GHOSTTY_TERMINAL_CURSOR_STYLE_UNDERLINE, "block_hollow": GHOSTTY_TERMINAL_CURSOR_STYLE_BLOCK_HOLLOW,
    ]

    private static func parse(_ value: String) -> GhosttyColorRgb? {
        var color = GhosttyColorRgb()
        let parsed = value.utf8CString.withUnsafeBufferPointer { ghostty_color_parse($0.baseAddress, $0.count - 1, &color) }
        return parsed == GHOSTTY_SUCCESS ? color : nil
    }

    /// defaultColors reads the terminal's current default colors and its first 16 palette slots.
    func defaultColors() -> (background: UInt32, foreground: UInt32, palette: [UInt32]) {
        ghostty_render_state_update(renderState, terminal)
        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        let palette = withUnsafeBytes(of: colors.palette) { raw in
            Array(raw.bindMemory(to: GhosttyColorRgb.self).prefix(16)).map(Self.pack)
        }
        return (Self.pack(colors.background), Self.pack(colors.foreground), palette)
    }

    /// frame reads the viewport into cells.
    func frame() -> VTFrame {
        ghostty_render_state_update(renderState, terminal)
        var colors = GhosttyRenderStateColors()
        colors.size = MemoryLayout<GhosttyRenderStateColors>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_COLORS, &colors)
        var cursor = GhosttyRenderStateCursor()
        cursor.size = MemoryLayout<GhosttyRenderStateCursor>.size
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_CURSOR, &cursor)
        ghostty_render_state_get(renderState, GHOSTTY_RENDER_STATE_DATA_ROW_ITERATOR, &rowIterator)
        var cells: [[VTCell]] = []
        var wraps: [Bool] = []
        var above: [VTCell]?
        var below: [VTCell]?
        var ids: [VTRowID] = []
        while ghostty_render_state_row_iterator_next(rowIterator) {
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_CELLS, &rowCells)
            var id = GhosttyRenderStateRowId()
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_ID, &id)
            ids.append(VTRowID(low: id.bits.0, high: id.bits.1))
            var y: Int32 = 0
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_VIEWPORT_Y, &y)
            let line = readRow()
            if y < 0 {
                above = line
                continue
            }
            if Int(y) >= rows {
                below = line
                continue
            }
            cells.append(line)
            var row: GhosttyRow = 0
            ghostty_render_state_row_get(rowIterator, GHOSTTY_RENDER_STATE_ROW_DATA_RAW, &row)
            var wrap = false
            ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP, &wrap)
            wraps.append(wrap)
        }
        let images = images.placed(in: renderState, of: terminal, cell: Self.cellPixels)
        ghostty_render_state_clean(renderState)
        let shown = cursor.visible && cursor.viewport_has_value
        return VTFrame(cols: cols, rows: rows, cells: cells, wraps: wraps, foreground: Self.pack(colors.foreground),
                       background: Self.pack(colors.background), readable: readable,
                       cursor: shown ? VTFrame.Cursor(x: Int(cursor.viewport_x), y: Int(cursor.viewport_y), shape: Self.shape(cursor.visual_style),
                                                      color: colors.cursor_has_value ? Self.pack(colors.cursor) : nil,
                                                      blinking: cursor.blinking) : nil, above: above, below: below, ids: ids, images: images)
    }

    private static func shape(_ style: GhosttyRenderStateCursorVisualStyle) -> VTFrame.Cursor.Shape {
        switch style {
        case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BAR: .bar
        case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_UNDERLINE: .underline
        case GHOSTTY_RENDER_STATE_CURSOR_VISUAL_STYLE_BLOCK_HOLLOW: .hollow
        default: .block
        }
    }

    private func readRow() -> [VTCell] {
        var line: [VTCell] = []
        var codepoints = [UInt32](repeating: 0, count: 32)
        while ghostty_render_state_row_cells_next(rowCells) {
            var raw: GhosttyCell = 0
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_RAW, &raw)
            var wide = GHOSTTY_CELL_WIDE_NARROW
            ghostty_cell_get(raw, GHOSTTY_CELL_DATA_WIDE, &wide)
            var count: UInt32 = 0
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_LEN, &count)
            var text = ""
            if count > 0 {
                if Int(count) > codepoints.count { codepoints = [UInt32](repeating: 0, count: Int(count)) }
                codepoints.withUnsafeMutableBufferPointer { buffer in
                    _ = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_GRAPHEMES_BUF, buffer.baseAddress)
                }
                if codepoints[0] != TerminalImages.placeholder {
                    text = String(String.UnicodeScalarView(codepoints[0..<Int(count)].compactMap(Unicode.Scalar.init)))
                }
            }
            var style = GhosttyStyle()
            style.size = MemoryLayout<GhosttyStyle>.size
            ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_STYLE, &style)
            var fg = GhosttyColorRgb()
            let hasFg = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_FG_COLOR, &fg) == GHOSTTY_SUCCESS
            var bg = GhosttyColorRgb()
            let hasBg = ghostty_render_state_row_cells_get(rowCells, GHOSTTY_RENDER_STATE_ROW_CELLS_DATA_BG_COLOR, &bg) == GHOSTTY_SUCCESS
            line.append(VTCell(text: text, fg: hasFg ? Self.pack(fg) : nil, bg: hasBg ? Self.pack(bg) : nil, bold: style.bold,
                               italic: style.italic, faint: style.faint, inverse: style.inverse,
                               underline: style.underline != Int32(GHOSTTY_SGR_UNDERLINE_NONE.rawValue), invisible: style.invisible,
                               blended: Self.same(style.fg_color, style.bg_color),
                               wide: wide == GHOSTTY_CELL_WIDE_WIDE, spacer: wide == GHOSTTY_CELL_WIDE_SPACER_TAIL,
                               filler: wide == GHOSTTY_CELL_WIDE_SPACER_HEAD))
        }
        return line
    }

    /// same is whether a program asked for one color twice. Resolved colors cannot tell, since the phone's palette draws
    /// white and bright black in one gray.
    private static func same(_ fg: GhosttyStyleColor, _ bg: GhosttyStyleColor) -> Bool {
        guard fg.tag == bg.tag else { return false }
        switch fg.tag {
        case GHOSTTY_STYLE_COLOR_PALETTE: return fg.value.palette == bg.value.palette
        case GHOSTTY_STYLE_COLOR_RGB: return pack(fg.value.rgb) == pack(bg.value.rgb)
        default: return false
        }
    }

    private func installReplies() {
        let replies: GhosttyTerminalWritePtyFn? = onReply == nil ? nil : { _, userdata, data, length in
            guard let userdata, let data else { return }
            Unmanaged<VTerminal>.fromOpaque(userdata).takeUnretainedValue().onReply?(Data(bytes: data, count: length))
        }
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(replies, to: UnsafeRawPointer?.self))
    }

    private static func pack(_ color: GhosttyColorRgb) -> UInt32 {
        UInt32(color.r) << 16 | UInt32(color.g) << 8 | UInt32(color.b)
    }
}
