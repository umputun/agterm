import AppKit
import SwiftHighlight
import agtermCore

/// NativeTextPage shows a text file without WebKit: a source file, a patch or a log tail, on this Mac or read from the
/// Mac that opened it. The file is read and its attributed text built off the main actor; a load a later reload or a
/// close overtook is dropped.
@MainActor
final class NativeTextPage: OverlayPage {
    let id: UUID
    let backgroundColor: String?
    let usesSavedStore = false
    private(set) var overlay: HtmlOverlay
    private weak var sink: (any HtmlPageSink)?
    private let reads: TextPageReads?
    private let revision: HtmlReplicaRevision
    private let textView: NativeTextView
    private var theme: NativeTextTheme
    private var document: NativeTextDocument?
    /// load counts reads, so a read a later one or a close overtook is dropped.
    private var load = 0
    /// paint counts renders, so only the newest document in the current theme reaches the view.
    private var paint = 0
    /// settling is the read whose document is waiting to be drawn; its first paint reports the page loaded.
    private var settling: Int?
    private var shown = false
    private var appliedRevision: Int
    private var closed = false

    /// shows is true for the sources this page draws: a text file here or on the Mac that opened it.
    static func shows(_ source: HtmlSource) -> Bool {
        switch source {
        case .text, .replica(_, .text): true
        default: false
        }
    }

    init(overlay: HtmlOverlay, sink: any HtmlPageSink, backgroundColor: String?, theme: HtmlOverlayTheme, zoom: Double,
         replica: HtmlReplicaLink?) {
        id = overlay.id
        self.overlay = overlay
        self.sink = sink
        self.backgroundColor = backgroundColor
        self.theme = NativeTextTheme(theme, zoom: zoom)
        appliedRevision = overlay.reloadRevision
        let revision = HtmlReplicaRevision()
        revision.value = overlay.reloadRevision
        self.revision = revision
        reads = switch overlay.source {
        case .replica(let path, _): replica.map { .replica(path, link: $0, revision: revision) }
        default: .local(Self.path(of: overlay.source))
        }
        textView = NativeTextView(theme: self.theme, gutter: overlay.textLog == nil)
        textView.setWrap(overlay.textWrap)
        read()
    }

    var view: NSView { textView }
    var focusView: NSView { textView.body }
    var textSteps: (any TextPageSteps)? { nil }

    private static func path(of source: HtmlSource) -> String {
        switch source {
        case .text(let path, _), .replica(let path, _): path
        default: ""
        }
    }

    // a line past the end of the file opens the page as if none was asked for
    private func targetLine(in document: NativeTextDocument) -> Int? {
        guard overlay.textLog == nil else { return nil }
        let line: Int? = switch overlay.source {
        case .text(_, let line), .replica(_, .text(let line)): line
        default: nil
        }
        guard let line, (1...document.lines.lineCount).contains(line) else { return nil }
        return line - 1
    }

    /// wire gives the body what only the Mac's store provides: split focus, activity and Esc.
    func wire(to store: AppStore) {
        let id = id
        textView.setAccessibilityIdentifier("htmlOverlay.page")
        textView.body.onFocus = { [weak store] in
            guard let slot = store?.htmlOverlaySlot(id), let pane = slot.pane else { return }
            slot.session.splitFocused = pane == .right
        }
        // mirrors deferMouseToAsk: a click on a session-wide page beside a pane ask selects the uncovered pane
        textView.body.onClick = { [weak store] in
            guard let slot = store?.htmlOverlaySlot(id), slot.pane == nil, let target = slot.session.askTargetPane else { return }
            slot.session.splitFocused = target == .left
        }
        textView.body.onUserInput = { [weak store] in store?.noteUserActivity() }
        textView.body.onCancel = { [weak store] in store?.closeViewerOnEscape(id) }
        textView.body.loadFailed = { [weak store] in store?.htmlOverlay(withID: id)?.loadState == .failed }
    }

    func apply(_ overlay: HtmlOverlay) {
        self.overlay = overlay
        if overlay.textWrap != textView.wrapped { textView.setWrap(overlay.textWrap) }
        guard overlay.reloadRevision != appliedRevision else { return }
        appliedRevision = overlay.reloadRevision
        revision.value = overlay.reloadRevision
        read()
    }

    // only a read settles the load state, once the view holds its text. The model hears of it from a task, since a page
    // is built and reloaded inside a view update, where a model write must not happen
    private func read() {
        guard let reads else { return }
        load += 1
        let load = load, path = Self.path(of: overlay.source), log = overlay.textLog
        let reload = document != nil
        Task { [weak self] in
            guard let self, load == self.load else { return }
            sink?.setHtmlPage(id, HtmlPageInfo(page: path, title: nil, canGoBack: false, canGoForward: false))
            if reload { sink?.setHtmlLoadState(id, state: .loading, error: nil) }
            let text: Result<String, HtmlReplicaLink.ReadFailure>
            if let log {
                text = await Self.readLog(path, tail: log.tail, reads: reads)
            } else {
                text = await reads.text()
            }
            guard load == self.load else { return }
            switch text {
            case .failure(let failure):
                settling = nil
                sink?.setHtmlLoadState(id, state: .failed, error: failure.message)
            case .success(let text):
                let document = await Task.detached(priority: .userInitiated) {
                    NativeTextDocument(text: text, path: path, log: log != nil)
                }.value
                guard load == self.load else { return }
                self.document = document
                settling = load
                render()
            }
        }
    }

    // a log page shows its tail once, and a file it cannot read yet as empty, as a log page waiting for its file does;
    // following it is `LogFollower`'s
    private static func readLog(_ path: String, tail: Int, reads: TextPageReads) async -> Result<String, HtmlReplicaLink.ReadFailure> {
        guard case .success(let read?) = await reads.log(path, tail, nil) else { return .success("") }
        return .success(read.snapshot?.text ?? "")
    }

    // renders the newest document in the current theme off the main actor: a newer read or a theme or zoom change
    // starts another and drops this one. A page already shown keeps its top line; the first show goes to the target
    // line, or a log's end
    private func render() {
        guard let document else { return textView.applyTheme(theme) }
        paint += 1
        let paint = paint, theme = theme
        Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) { document.render(theme) }.value
            guard let self, paint == self.paint, !closed else { return }
            let keepTop = shown
            shown = true
            textView.applyTheme(theme)
            textView.show(rendered.text, lines: document.lines, bands: document.bands(theme), target: targetLine(in: document),
                          keepTop: keepTop)
            if overlay.textLog != nil, !keepTop { textView.scrollToEnd() }
            if let settling, settling == load {
                self.settling = nil
                sink?.setHtmlLoadState(id, state: .loaded, error: nil)
            }
        }
    }

    func applyTheme(_ theme: HtmlOverlayTheme) {
        self.theme = NativeTextTheme(theme, zoom: self.theme.zoom)
        render()
    }

    func setZoom(_ zoom: Double) {
        guard zoom != theme.zoom else { return }
        theme.zoom = zoom
        render()
    }

    func setOnScreen(_: Bool) {}

    func setDropsEnabled(_ enabled: Bool) {
        textView.setDropsEnabled(enabled)
    }

    func focusSearch() {
        textView.window?.makeFirstResponder(textView.body)
    }

    func navigate(_ navigation: HtmlNavigation) -> String? {
        switch navigation {
        case .back: OverlayHtmlError.noHistory(.back)
        case .forward: OverlayHtmlError.noHistory(.forward)
        case .browser:
            if case .replica = overlay.source { OverlayHtmlError.remoteFile } else { OverlayHtmlError.textInOverlay }
        case .finder:
            if case .replica = overlay.source { OverlayHtmlError.remoteFile } else { OverlayHtmlError.finderRequiresFile }
        }
    }

    func copyLink() {
        HtmlOverlayRegistry.shared.sharing.copy(URL(fileURLWithPath: Self.path(of: overlay.source)).absoluteString)
    }

    func retryClose(in _: any HtmlPageSink) {}

    func close() {
        guard !closed else { return }
        closed = true
        load += 1
        paint += 1
        textView.body.onFocus = nil
        textView.body.onUserInput = nil
        textView.body.onCancel = nil
    }
}

/// NativeTextDocument is a text page's content as the native page draws it, kept so a theme or zoom change redraws
/// without reading the file again.
struct NativeTextDocument: Sendable {
    let plain: String
    let lines: TextLineIndex
    /// runs are the SGR styles of text that carried escapes; empty when it carried none or showed as a patch.
    let runs: [TextStyleRun]
    /// language is the grammar the text is highlighted in, nil when it shows plain or in its writer's colors.
    let language: String?
    let diff: DiffLayout?

    /// Rendered is attributed text built off the main actor and handed to the view, which copies it into its storage.
    struct Rendered: @unchecked Sendable {
        let text: NSAttributedString
    }

    init(text raw: String, path: String, log: Bool) {
        let styled = StyledText.parse(raw)
        plain = styled.plain
        lines = TextLineIndex(plain as NSString)
        // measured before escapes go, as the web page measures it
        let highlight = raw.utf8.count <= TextPage.maxHighlightBytes
        // a unified patch shows its bands and per-file syntax whatever its escapes said, as the web page does
        if !log, TextPage.isDiff(file: path),
           let layout = TextPage.diffLayout(plain, languages: highlight ? TextPage.diffLanguages(in: plain) : [:]) {
            runs = []
            language = nil
            diff = layout
            return
        }
        diff = nil
        runs = styled.runs
        // text with escapes shows its writer's colors, never the language's, even when every run is plain
        let escaped = raw.unicodeScalars.contains { $0.value == 0x1B }
        language = highlight && !escaped ? TextPage.grammar(forFile: path) : nil
    }

    func bands(_ theme: NativeTextTheme) -> [(rows: ClosedRange<Int>, color: NSColor)] {
        diff?.bands.map { ($0.rows, $0.added ? theme.addedBand : theme.removedBand) } ?? []
    }

    func render(_ theme: NativeTextTheme) -> Rendered {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = theme.lineHeight
        paragraph.maximumLineHeight = theme.lineHeight
        let text = NSMutableAttributedString(string: plain, attributes: [.font: theme.font, .foregroundColor: theme.textColor,
                                                                         .paragraphStyle: paragraph])
        text.beginEditing()
        if let diff {
            paint(diff, into: text, theme: theme)
        } else if !runs.isEmpty {
            paintRuns(into: text, theme: theme)
        } else if let language {
            Self.highlight(plain, language: language, theme: theme) { range, attributes in
                text.addAttributes(attributes, range: range)
            }
        }
        text.endEditing()
        return Rendered(text: text)
    }

    private func paintRuns(into text: NSMutableAttributedString, theme: NativeTextTheme) {
        var at = 0
        for run in runs {
            defer { at += run.length }
            guard !run.style.isPlain else { continue }
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let color = run.style.foreground.flatMap(theme.color) { attributes[.foregroundColor] = color }
            if let color = run.style.background.flatMap(theme.color) { attributes[.backgroundColor] = color }
            if run.style.bold { attributes[.font] = theme.boldFont }
            text.addAttributes(attributes, range: NSRange(location: at, length: run.length))
        }
    }

    // the names SwiftHighlight spells otherwise; a language it lacks shows plain
    private static let highlightNames = ["bash": "shell", "less": "scss", "objectivec": "objective-c"]

    /// highlight hands each colored stretch of `code` to `apply`, as ranges in `code`: its color and, for an
    /// italic or bold scope, its font.
    private static func highlight(_ code: String, language name: String, theme: NativeTextTheme,
                                  apply: (NSRange, [NSAttributedString.Key: Any]) -> Void) {
        let language = Language.named(highlightNames[name] ?? name)
        guard language.id != Language.plainText.id else { return }
        let highlighted = language.highlight(code).nsAttributedString(theme: theme.syntax, font: theme.font)
        highlighted.enumerateAttributes(in: NSRange(location: 0, length: highlighted.length)) { attributes, range, _ in
            var kept: [NSAttributedString.Key: Any] = [:]
            if let color = attributes[.foregroundColor] { kept[.foregroundColor] = color }
            if let font = attributes[.font] { kept[.font] = font }
            apply(range, kept)
        }
    }

    // offsets are ascending row starts; the row holding `location` is the last one starting at or before it
    private static func row(at location: Int, in offsets: [Int]) -> Int {
        var low = 0, high = offsets.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if offsets[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    // a row's marker column is kept in the text for search and copy but drawn zero width, as text.css does; each
    // hunk's old and new sides are highlighted as one piece of code each, so a construct spanning rows stays whole
    private func paint(_ diff: DiffLayout, into text: NSMutableAttributedString, theme: NativeTextTheme) {
        let string = plain as NSString
        let starts = lines.starts
        let marker: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 0.01, weight: .regular),
                                                     .foregroundColor: NSColor.clear]
        func content(_ row: Int) -> NSRange {
            NSRange(location: starts[row], length: max(0, starts[row + 1] - starts[row] - (row + 2 < starts.count ? 1 : 0)))
        }
        for (index, row) in diff.rows.enumerated() where index + 1 < starts.count {
            let range = content(index)
            guard range.length > 0 else { continue }
            switch row.kind {
            case .meta: text.addAttribute(.foregroundColor, value: theme.mutedColor, range: range)
            case .noNewline: break
            case .context, .removed, .added: text.addAttributes(marker, range: NSRange(location: range.location, length: 1))
            }
        }
        for side in diff.sides {
            for (rows, keep) in [(side.old, DiffRow.Kind.removed), (side.new, nil)] {
                let pieces = rows.map { row -> NSRange in
                    let range = content(row)
                    return range.length > 0 ? NSRange(location: range.location + 1, length: range.length - 1) : range
                }
                let code = pieces.map { string.substring(with: $0) }.joined(separator: "\n")
                var offsets: [Int] = []
                var at = 0
                for piece in pieces {
                    offsets.append(at)
                    at += piece.length + 1
                }
                Self.highlight(code, language: side.language, theme: theme) { range, attributes in
                    var row = Self.row(at: range.location, in: offsets)
                    var location = range.location
                    let end = NSMaxRange(range)
                    // a colored stretch can cross rows, so it is cut at each row's end
                    while row < pieces.count, location < end {
                        let rowEnd = offsets[row] + pieces[row].length
                        let length = min(end, rowEnd) - location
                        if length > 0, keep == nil || diff.rows[rows[row]].kind == keep {
                            text.addAttributes(attributes, range: NSRange(location: pieces[row].location + location - offsets[row],
                                                                          length: length))
                        }
                        row += 1
                        location = row < pieces.count ? max(location, offsets[row]) : end
                    }
                }
            }
        }
    }
}
