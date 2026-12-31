import AppKit
import ImageIO
import agtermCore

/// NativeMarkdown is a markdown file laid out for the native page: the text it shows, the role each stretch of it
/// plays, and its decoded pictures, so a theme or zoom change draws it again without parsing.
struct NativeMarkdown: @unchecked Sendable {
    let plain: String
    fileprivate let blocks: [(range: NSRange, block: Block)]
    fileprivate let spans: [(range: NSRange, inline: Inline)]
    /// pictures are the shown attachments: where each sits and which decoded image it shows.
    fileprivate let pictures: [(location: Int, image: Int)]
    private let images: [CGImage?]
    /// links are the targets of the followable links, and linked where each sits, as an index into them.
    private let links: [MarkdownLink]
    private let linked: [(range: NSRange, link: Int)]
    /// anchors maps each heading's slug to where the heading starts.
    private let anchors: [String: Int]
    /// headings are the document's headings in order, each where it starts and with its text as the browser has it.
    let headings: [(location: Int, text: String)]
    /// sections are the `<details>` sections, laid out open: every offset here counts their whole text.
    let sections: [MarkdownFolds.Section]
    private let summaries: [(range: NSRange, section: Int)]
    /// sources are the source lines each line of `plain` was drawn from, empty unless the parse asked for them.
    let sources: [ReviewLines?]

    /// shownPictures bounds the attachments a page draws, as `render.js` bounds its pictures.
    static let shownPictures = MarkdownPage.maxImages

    /// Parsed is a file split from its frontmatter and parsed once, with the picture sources its body names, so the
    /// pictures can be read, here or on another Mac, before the layout that needs them.
    struct Parsed: Sendable {
        let yaml: String?
        let body: String
        let parsed: AttributedString?
        let sources: [String]
        /// bodyLine is the source line `body` starts on, nil when no positions were asked for.
        let bodyLine: Int?
    }

    /// parse reads `markdown`; `positions` keeps the source lines of every block, for notes pinned to them.
    static func parse(_ markdown: String, positions: Bool = false) -> Parsed {
        let split = MarkdownPage.frontmatter(markdown)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full,
                                                              failurePolicy: .returnPartiallyParsedIfPossible,
                                                              appliesSourcePositionAttributes: positions)
        let parsed = try? AttributedString(markdown: split.body, options: options)
        return Parsed(yaml: split.yaml, body: split.body, parsed: parsed, sources: parsed?.runs.compactMap { $0.imageURL?.relativeString } ?? [],
                      bodyLine: positions ? markdown.utf8.count { $0 == 0x0A } - split.body.utf8.count { $0 == 0x0A } + 1 : nil)
    }

    /// init lays out `parsed` with the pictures `embedding` holds; `links` is which neighbouring files
    /// the page may open; other links stay text.
    /// `keepsBreaks` starts a new line at each line break inside a paragraph, as a review's cards do.
    init(_ parsed: Parsed, embedding: MarkdownEmbedding, links: MarkdownLink.Reach, keepsBreaks: Bool = false) {
        let images = embedding.pictures.map(Self.decode)
        var builder = Builder(references: embedding.references.filter { images[$0.value] != nil }, links: links, keepsBreaks: keepsBreaks,
                              bodyLine: parsed.bodyLine)
        if let yaml = parsed.yaml { builder.frontmatter(yaml) }
        if let tree = parsed.parsed {
            builder.walk(tree)
        } else {
            builder.literal(parsed.body)
        }
        plain = builder.text as String
        blocks = builder.blocks
        spans = builder.spans
        pictures = builder.pictures
        self.images = images
        self.links = builder.targets
        linked = builder.linked
        var anchors: [String: Int] = [:]
        for (slug, heading) in zip(MarkdownLink.slugs(builder.headings.map(\.text)), builder.headings) where anchors[slug] == nil {
            anchors[slug] = heading.location
        }
        self.anchors = anchors
        headings = builder.headings
        sections = builder.sections
        summaries = builder.summaries
        sources = parsed.bodyLine == nil ? [] : builder.sources
    }

    /// link is the target of the followable link numbered `index`, as the shown text's `markdownLink` attribute names it.
    func link(_ index: Int) -> MarkdownLink? {
        links.indices.contains(index) ? links[index] : nil
    }

    /// anchor is where the heading `slug` names starts, nil when no heading has it.
    func anchor(_ slug: String) -> Int? {
        anchors[slug]
    }

    // a thumbnail with no size cap is the whole picture, and only a thumbnail applies the EXIF orientation
    private static func decode(_ picture: MarkdownEmbedding.Picture) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(picture.data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// render draws the file in `theme`, or a review's card in `face`: the document's own font with its lines set closer.
    func render(_ theme: NativeTextTheme, face: NSFont? = nil) -> NSAttributedString {
        var style = Styler(theme: theme, face: face)
        let text = NSMutableAttributedString(string: plain, attributes: [.font: style.body, .foregroundColor: theme.textColor])
        for (range, block) in blocks { style.apply(block, to: range, in: text) }
        for (range, inline) in spans { style.apply(inline, to: range, in: text) }
        for (location, index) in pictures {
            guard let image = images[index] else { continue }
            text.addAttribute(.attachment, value: MarkdownPicture(image, zoom: theme.zoom), range: NSRange(location: location, length: 1))
        }
        for (range, index) in linked {
            text.addAttributes([.markdownLink: index, .cursor: NSCursor.pointingHand], range: range)
        }
        for (range, section) in summaries {
            text.addAttributes([.markdownSection: section, .cursor: NSCursor.pointingHand], range: range)
        }
        for case (let range, let block) in blocks {
            if case .cell(let cell) = block.kind { style.measure(text.attributedSubstring(from: range), in: cell) }
        }
        return text
    }

    /// shown is `rendered`, the text `render` made, with the closed sections' bodies left out and each triangle set.
    /// It cuts whole paragraphs, so no table or code box style moves to the line left beside the cut.
    static func shown(_ rendered: NSAttributedString, folds: MarkdownFolds) -> NSAttributedString {
        guard !folds.sections.isEmpty else { return rendered }
        let text = NSMutableAttributedString(attributedString: rendered)
        text.beginEditing()
        for (index, section) in folds.sections.enumerated() {
            text.replaceCharacters(in: NSRange(location: section.marker, length: 1), with: folds.open.contains(index) ? "▼" : "▶")
        }
        for body in folds.hidden.reversed() {
            text.deleteCharacters(in: NSRange(location: body.lowerBound, length: body.count))
        }
        text.endEditing()
        return text
    }
}

extension NSAttributedString.Key {
    /// markdownLink marks a followable link's text with its index into the page's links. AppKit knows nothing of it,
    /// so it opens, previews and drags nothing; the page follows the click.
    static let markdownLink = NSAttributedString.Key("agtermMarkdownLink")
    /// markdownSection marks a `<details>` section's summary line with its index into the page's sections.
    static let markdownSection = NSAttributedString.Key("agtermMarkdownSection")
}

extension NativeTextDocument {
    init(markdown parsed: NativeMarkdown.Parsed, embedding: MarkdownEmbedding, links: MarkdownLink.Reach) {
        let laid = NativeMarkdown(parsed, embedding: embedding, links: links)
        self.markdown = laid
        styled = StyledText(plain: laid.plain)
        lines = TextLineIndex(laid.plain as NSString)
        language = nil
        diff = nil
        isDiff = false
        records = nil
        isTable = false
    }
}

// MARK: - layout

private struct Block {
    enum Kind { case paragraph, heading(Int), code(String?), rule, cell(Cell) }
    struct Cell {
        let table: Int
        let row: Int
        let column: Int
        let columns: Int
        let alignment: NSTextAlignment
    }
    enum Spacing { case none, item, block }

    var kind: Kind
    /// id groups a code box's lines and a table's cells.
    var id: Int
    /// quotes are the block quotes around the block, outermost first.
    var quotes: [Int] = []
    var depth = 0
    /// marker is the length of the list marker and tab a list item's first block starts with, 0 for any other block.
    var marker = 0
    var spacing = Spacing.block
}

private struct Inline: OptionSet {
    let rawValue: Int
    static let bold = Inline(rawValue: 1)
    static let italic = Inline(rawValue: 2)
    static let code = Inline(rawValue: 4)
    static let strike = Inline(rawValue: 8)
    static let link = Inline(rawValue: 16)
    static let alt = Inline(rawValue: 32)
    static let marker = Inline(rawValue: 64)
    static let done = Inline(rawValue: 128)
    static let triangle = Inline(rawValue: 256)
}

private struct Piece {
    var text: String
    var inline: Inline = []
    var picture: Int?
    var link: Int?
    /// plain is the text the browser shows for the piece when it differs from what is drawn.
    var plain: String?
    /// section is the `<details>` section whose summary line the piece belongs to.
    var section: Int?
}

/// SourceLines says which source lines a block's drawn lines came from: all of them alike, or one each from `first` on.
private enum SourceLines {
    case all(ReviewLines)
    case each(first: Int, last: Int)

    func line(_ index: Int) -> ReviewLines {
        switch self {
        case .all(let lines): lines
        case .each(let first, let last): ReviewLines(min(first + index, last), min(first + index, last))
        }
    }

    /// joined covers both blocks, the parts of one paragraph or the cells of one row.
    static func joined(_ lhs: ReviewLines?, _ rhs: ReviewLines?) -> ReviewLines? {
        guard let lhs, let rhs else { return lhs ?? rhs }
        return ReviewLines(min(lhs.first, rhs.first), max(lhs.last, rhs.last))
    }
}

private struct Builder {
    /// references maps each picture reference to the decoded image it shows.
    let references: [String: Int]
    let links: MarkdownLink.Reach
    let keepsBreaks: Bool
    /// bodyLine is the source line the parsed text starts on, nil when the parse kept no positions.
    let bodyLine: Int?
    let text = NSMutableString()
    var targets: [MarkdownLink] = []
    var linked: [(range: NSRange, link: Int)] = []
    var headings: [(location: Int, text: String)] = []
    var blocks: [(range: NSRange, block: Block)] = []
    var spans: [(range: NSRange, inline: Inline)] = []
    var pictures: [(location: Int, image: Int)] = []
    var sections: [MarkdownFolds.Section] = []
    var summaries: [(range: NSRange, section: Int)] = []
    /// sources are the source lines of each line of `text`.
    var sources: [ReviewLines?] = []
    // the source lines of the block being placed
    private var origin: ReviewLines?
    // the sections still open around the walk, and whether the innermost has shown nothing yet
    private var around: [Int] = []
    private var awaiting = false
    private var shown = 0
    private var items: Set<Int> = []
    private var lists: Set<Int> = []
    private var nextID = -1
    private var table: Table?

    private struct Item {
        let id: Int
        let ordinal: Int
        let ordered: Bool
        let list: Int
    }

    // a table's cells arrive run by run, so it is laid out once its last cell is in
    private struct Table {
        let id: Int
        let columns: [NSTextAlignment]
        let quotes: [Int]
        let depth: Int
        var cells: [Int: [Int: [Piece]]] = [:]
        var origins: [Int: ReviewLines] = [:]
    }

    init(references: [String: Int], links: MarkdownLink.Reach, keepsBreaks: Bool, bodyLine: Int?) {
        self.references = references
        self.links = links
        self.keepsBreaks = keepsBreaks
        self.bodyLine = bodyLine
    }

    mutating func frontmatter(_ yaml: String) {
        emit([Piece(text: yaml)], Block(kind: .code("yaml"), id: freshID()), from: .each(first: 2, last: .max))
    }

    mutating func literal(_ markdown: String) {
        emit([Piece(text: markdown)], Block(kind: .paragraph, id: freshID()), from: .each(first: bodyLine ?? 1, last: .max))
    }

    // the runs of one block, gathered until the next block starts
    private struct Group {
        let key: Int
        let components: [PresentationIntent.IntentType]
        var pieces: [Piece] = []
        var origin: ReviewLines?
    }

    mutating func walk(_ parsed: AttributedString) {
        var group: Group?
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let lines = lines(of: run)
            if run.inlinePresentationIntent?.contains(.blockHTML) == true {
                if let open = group {
                    origin = open.origin
                    place(open.pieces, components: open.components)
                }
                group = nil
                origin = lines
                html(String(parsed[run.range].characters), components: components)
                continue
            }
            var text = String(parsed[run.range].characters)
            if run.inlinePresentationIntent?.contains(.inlineHTML) == true {
                text = MarkdownDisclosure.withoutComments(text)
                if text.isEmpty { continue }
            }
            // a run with no block intent stands alone
            let key = components.first?.identity ?? freshID()
            if let open = group, open.key != key {
                origin = open.origin
                place(open.pieces, components: open.components)
                group = nil
            }
            let piece = piece(text, inline: run.inlinePresentationIntent ?? [],
                              link: run.link, image: run.imageURL)
            if group == nil { group = Group(key: key, components: components) }
            group?.pieces.append(piece)
            let whole = SourceLines.joined(group?.origin, lines)
            group?.origin = whole
        }
        if let group {
            origin = group.origin
            place(group.pieces, components: group.components)
        }
        while !around.isEmpty { closeSection([]) }
        flushTable()
        // a body goes with the line ends of its own paragraphs, except at the end of the text, where none follows
        for index in sections.indices where !sections[index].body.isEmpty {
            let body = sections[index].body
            sections[index].body = body.upperBound < text.length ? (body.lowerBound + 1)..<(body.upperBound + 1) : body
        }
    }

    private func lines(of run: AttributedString.Runs.Run) -> ReviewLines? {
        // text after a bare email address can get line 0 from Foundation, where real lines start at 1
        guard let bodyLine, let position = run.markdownSourcePosition, position.startLine >= 1 else { return nil }
        return ReviewLines(position.startLine + bodyLine - 1, position.endLine + bodyLine - 1)
    }

    private mutating func html(_ html: String, components: [PresentationIntent.IntentType]) {
        for token in MarkdownDisclosure.tokens(html, depth: around.count, awaiting: awaiting) {
            switch token {
            case .text(let text): place([Piece(text: text)], components: components, raw: true)
            case .open(let expanded):
                nameSection(MarkdownDisclosure.defaultSummary, components)
                around.append(sections.count)
                sections.append(MarkdownFolds.Section(marker: 0, body: 0..<0, expanded: expanded))
                awaiting = true
            case .summary(let label): nameSection(label, components)
            case .close: closeSection(components)
            }
        }
    }

    // every section gets a summary line, or a closed one could not be opened
    private mutating func nameSection(_ label: String, _ components: [PresentationIntent.IntentType]) {
        guard awaiting, let section = around.last else { return }
        awaiting = false
        place([Piece(text: Self.triangle, inline: .triangle, section: section), Piece(text: "\u{2002}" + label, section: section)],
              components: components, raw: true)
        sections[section].body = text.length..<text.length
    }

    private mutating func closeSection(_ components: [PresentationIntent.IntentType]) {
        nameSection(MarkdownDisclosure.defaultSummary, components)
        flushTable()
        guard let section = around.popLast() else { return }
        sections[section].body = sections[section].body.lowerBound..<text.length
    }

    // stands for the triangle in the searched text, so Find never stops on one; `shown` draws the real one
    private static let triangle = "\u{FFFC}"

    private mutating func freshID() -> Int {
        nextID -= 1
        return nextID
    }

    private mutating func piece(_ text: String, inline: InlinePresentationIntent, link: URL?, image: URL?) -> Piece {
        var flags: Inline = []
        if inline.contains(.stronglyEmphasized) { flags.insert(.bold) }
        if inline.contains(.emphasized) { flags.insert(.italic) }
        if inline.contains(.code) { flags.insert(.code) }
        if inline.contains(.strikethrough) { flags.insert(.strike) }
        // a link render.js would strip stays plain text, as page.css draws an `a` with no `href`
        var target: Int?
        if let link, let followed = MarkdownLink(link.relativeString, links: links) {
            flags.insert(.link)
            targets.append(followed)
            target = targets.count - 1
        }
        if let image {
            let source = image.relativeString
            let reference = source.removingPercentEncoding ?? source
            if let index = references[reference], shown < NativeMarkdown.shownPictures {
                shown += 1
                return Piece(text: "\u{FFFC}", picture: index)
            }
            let alt = text == "\u{FFFC}" ? "" : text
            let label = alt.isEmpty ? reference : alt
            return Piece(text: "[image: \(label)]", inline: .alt, plain: label)
        }
        if inline.contains(.lineBreak) || (keepsBreaks && inline.contains(.softBreak)) { return Piece(text: "\u{2028}", inline: flags, link: target) }
        return Piece(text: text, inline: flags, link: target)
    }

    // the innermost component is the block itself, except for raw HTML, whose components are only its containers
    private mutating func place(_ pieces: [Piece], components: [PresentationIntent.IntentType], raw: Bool = false) {
        nameSection(MarkdownDisclosure.defaultSummary, [])
        var quotes: [Int] = [], depth = 0, item: Item?
        for (index, component) in components.enumerated().dropFirst(raw ? 0 : 1) {
            switch component.kind {
            case .blockQuote: quotes.insert(component.identity, at: 0)
            case .listItem(let ordinal):
                depth += 1
                guard item == nil else { break }
                let list = components.indices.contains(index + 1) ? components[index + 1] : component
                let ordered = if case .orderedList = list.kind { true } else { false }
                item = Item(id: component.identity, ordinal: ordinal, ordered: ordered, list: list.identity)
            default: break
            }
        }
        let first = raw ? nil : components.first
        if case .tableCell(let column) = first?.kind { return cell(pieces, column: column, components: components) }
        flushTable()
        var block = Block(kind: .paragraph, id: first?.identity ?? freshID(), quotes: quotes, depth: depth)
        var pieces = pieces
        switch first?.kind {
        case .header(let level): block.kind = .heading(level)
        case .codeBlock(let language):
            block.kind = .code(language)
            if var last = pieces.popLast() {
                if last.text.hasSuffix("\n") { last.text.removeLast() }
                pieces.append(last)
            }
        case .thematicBreak:
            return emit([Piece(text: "\u{00A0}")], Block(kind: .rule, id: block.id, quotes: quotes, depth: depth), from: origin.map(SourceLines.all))
        case nil:
            for index in pieces.indices where pieces[index].text.hasSuffix("\n") { pieces[index].text.removeLast() }
        default: break
        }
        if let item, items.insert(item.id).inserted {
            block.spacing = lists.insert(item.list).inserted && depth == 1 ? .block : .item
            let paragraph = if case .paragraph = first?.kind, components.count > 1, components[1].identity == item.id { true } else { false }
            let marker = marker(for: item, depth: depth, first: &pieces, task: paragraph)
            block.marker = (marker.text as NSString).length
            pieces.insert(marker, at: 0)
        } else if item != nil {
            block.spacing = .item
        }
        guard case .code = block.kind, let origin else { return emit(pieces, block, from: origin.map(SourceLines.all)) }
        // a fenced block's lines include its fences, an indented one's only the code
        let count = pieces.reduce(1) { $0 + $1.text.utf8.count { $0 == 0x0A } }
        let fenced = origin.last - origin.first + 1 > count
        emit(pieces, block, from: .each(first: origin.first + (fenced ? 1 : 0), last: origin.last))
    }

    // a task box replaces the marker only when the item opens with a paragraph whose first piece is plain text
    // starting `[ ]`, `[x]` or `[X]`
    private func marker(for item: Item, depth: Int, first pieces: inout [Piece], task: Bool) -> Piece {
        if task, var lead = pieces.first, lead.inline.isEmpty, lead.picture == nil, lead.text.count > 3,
           lead.text.hasPrefix("["), let box = lead.text.dropFirst().first, " xX".contains(box),
           lead.text.dropFirst(2).first == "]", lead.text.dropFirst(3).first?.isWhitespace == true {
            lead.text = String(lead.text.dropFirst(4))
            pieces[0] = lead
            return box == " " ? Piece(text: "☐\t", inline: .marker) : Piece(text: "☑\t", inline: [.marker, .done])
        }
        if item.ordered { return Piece(text: "\(item.ordinal).\t", inline: .marker) }
        return Piece(text: ["•", "◦", "▪"][(depth - 1) % 3] + "\t", inline: .marker)
    }

    private mutating func cell(_ pieces: [Piece], column: Int, components: [PresentationIntent.IntentType]) {
        var row = 0, id = 0, spec: [PresentationIntent.TableColumn] = []
        for component in components.dropFirst() {
            switch component.kind {
            case .tableRow(let index): row = index
            case .table(let columns):
                id = component.identity
                spec = columns
            default: break
            }
        }
        if table?.id != id {
            flushTable()
            let columns: [NSTextAlignment] = spec.map { column in
                switch column.alignment {
                case .center: .center
                case .right: .right
                default: .left
                }
            }
            let quotes = components.compactMap { $0.kind == .blockQuote ? $0.identity : nil }.reversed()
            let depth = components.filter { if case .listItem = $0.kind { true } else { false } }.count
            table = Table(id: id, columns: columns, quotes: Array(quotes), depth: depth)
        }
        table?.cells[row, default: [:]][column, default: []] += pieces
        let whole = SourceLines.joined(table?.origins[row], origin)
        table?.origins[row] = whole
    }

    // rows the parser left empty send no runs, so the table is laid out from the rows that arrived
    private mutating func flushTable() {
        guard let table else { return }
        self.table = nil
        for (shownRow, row) in table.cells.keys.sorted().enumerated() {
            for column in table.columns.indices {
                let cell = Block.Cell(table: table.id, row: shownRow, column: column, columns: table.columns.count,
                                      alignment: table.columns[column])
                emit(table.cells[row]?[column] ?? [], Block(kind: .cell(cell), id: table.id, quotes: table.quotes, depth: table.depth),
                     from: table.origins[row].map(SourceLines.all))
            }
        }
    }

    private mutating func emit(_ pieces: [Piece], _ block: Block, from lines: SourceLines?) {
        var block = block
        if text.length == 0 { block.spacing = .none } else { text.append("\n") }
        let start = text.length
        for piece in pieces {
            let at = text.length
            text.append(piece.text)
            let range = NSRange(location: at, length: text.length - at)
            if let picture = piece.picture { pictures.append((at, picture)) }
            if !piece.inline.isEmpty, range.length > 0 { spans.append((range, piece.inline)) }
            if let link = piece.link, range.length > 0 { linked.append((range, link)) }
            if let section = piece.section {
                if piece.text == Self.triangle { sections[section].marker = at }
                summaries.append((range, section))
            }
        }
        // a heading's id comes from its text as the browser has it, which holds no list marker or shown picture
        if case .heading = block.kind {
            let shown = pieces.filter { $0.picture == nil && !$0.inline.contains(.marker) }
            headings.append((start, shown.map { $0.plain ?? $0.text }.joined().trimmingCharacters(in: .whitespaces)))
        }
        // an empty paragraph at the end of the text has no character to carry its style, so its cell or box is lost
        if text.length == start { text.append("\u{200B}") }
        blocks.append((NSRange(location: start, length: text.length - start), block))
        let drawn = (text.substring(from: start) as String).utf16.count { $0 == 0x0A } + 1
        sources += (0..<drawn).map { lines?.line($0) }
    }
}

// MARK: - drawing

private struct Styler {
    let theme: NativeTextTheme
    let body: NSFont
    /// compact is a card's text: its own font for everything, with headings and code close to its size.
    private let compact: Bool
    private let size: CGFloat
    private var boxes: [Int: NSTextBlock] = [:]
    private var quotes: [Int: NSTextBlock] = [:]
    private var gaps: [Int: NSTextBlock] = [:]
    private var tables: [Int: MarkdownTable] = [:]
    private let leading: CGFloat

    init(theme: NativeTextTheme, face: NSFont?) {
        self.theme = theme
        size = face?.pointSize ?? 15 * theme.scale
        body = face ?? NSFont.systemFont(ofSize: size)
        compact = face != nil
        leading = compact ? 1.4 : 1.6
    }

    private func em(_ value: CGFloat) -> CGFloat { value * size }

    private func bold(_ font: NSFont, size: CGFloat) -> NSFont {
        NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.bold), size: size) ?? font
    }

    // CSS line-height as spacing between the rows of a paragraph in `font`
    private func spacing(_ font: NSFont, height: CGFloat) -> CGFloat { max(0, font.pointSize * height - (font.ascender - font.descender)) }

    mutating func apply(_ block: Block, to range: NSRange, in text: NSMutableAttributedString) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        let indent = CGFloat(block.depth) * em(2)
        style.headIndent = indent
        style.firstLineHeadIndent = block.marker > 0 ? indent - em(1.4) : indent
        style.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        style.defaultTabInterval = em(2)
        style.lineSpacing = spacing(body, height: leading)
        let between = em(compact ? 0.5 : 0.9)
        let before: CGFloat = switch block.spacing {
        case .none: 0
        case .item: em(0.3)
        case .block: between
        }
        style.paragraphSpacingBefore = before
        var font = body, color = block.quotes.isEmpty ? theme.textColor : theme.mutedColor
        var blocks: [NSTextBlock] = []
        for id in block.quotes {
            if quotes[id] == nil, style.paragraphSpacingBefore > 0 {
                blocks.append(gap(id, style.paragraphSpacingBefore))
                style.paragraphSpacingBefore = 0
            } else if let gap = gaps[id] {
                blocks.append(gap)
            }
            blocks.append(quote(id))
        }
        switch block.kind {
        case .paragraph:
            break
        case .heading(let level):
            let scale: CGFloat = [1.4, 1.2, 1.08][safe: level - 1] ?? 1
            font = compact ? bold(body, size: size * 1.08) : NSFont.boldSystemFont(ofSize: size * scale)
            color = theme.headingColor
            if compact { break }
            style.lineSpacing = spacing(font, height: 1.3)
            style.paragraphSpacingBefore = block.spacing == .none ? 0 : font.pointSize * (level == 1 ? 0.4 : 1.6)
            // no spacing below: TextKit would add it to the next block's, where a browser keeps only the larger one
        case .code(let language):
            font = compact ? body : theme.mono(13.5)
            style.lineSpacing = spacing(font, height: 1.45)
            if boxes[block.id] == nil, style.paragraphSpacingBefore > 0 { blocks.append(gap(block.id, style.paragraphSpacingBefore)) }
            if boxes[block.id] != nil, let gap = gaps[block.id] { blocks.append(gap) }
            style.paragraphSpacingBefore = 0
            blocks.append(box(block.id, indent: indent))
            let code = NSRange(location: range.location + block.marker, length: range.length - block.marker)
            NativeTextDocument.highlight((text.string as NSString).substring(with: code), language: language ?? "",
                                         theme: theme, font: font) { found, attributes in
                text.addAttributes(attributes, range: NSRange(location: code.location + found.location, length: found.length))
            }
        case .rule:
            font = NSFont.systemFont(ofSize: 1)
            style.lineSpacing = 0
            style.paragraphSpacingBefore = em(1.6)
            // the next block adds its own
            style.paragraphSpacing = em(1.6) - between
            blocks.append(rule())
        case .cell(let cell):
            style.alignment = cell.alignment
            style.paragraphSpacingBefore = 0
            style.headIndent = 0
            style.firstLineHeadIndent = 0
            blocks.append(self.cell(cell, margin: before, indent: indent))
            if cell.row == 0 { font = compact ? bold(body, size: size) : NSFont.systemFont(ofSize: size, weight: .semibold) }
        }
        style.textBlocks = blocks
        let whole = (text.string as NSString).paragraphRange(for: range)
        text.addAttribute(.paragraphStyle, value: style, range: whole)
        if case .code = block.kind {
            // the highlighter set its own fonts for italic and bold scopes, which the block font must not replace
            text.enumerateAttribute(.font, in: range) { value, run, _ in
                if value == nil || (value as? NSFont) == body { text.addAttribute(.font, value: font, range: run) }
            }
        } else {
            text.addAttribute(.font, value: font, range: range)
        }
        if case .code = block.kind { return }
        text.addAttribute(.foregroundColor, value: color, range: range)
    }

    func apply(_ inline: Inline, to range: NSRange, in text: NSMutableAttributedString) {
        let base = text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? body
        var font = !inline.contains(.code) ? base : compact ? body.withSize(size * 0.93) : theme.mono(15 * 0.87)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if inline.contains(.bold) { traits.insert(.bold) }
        if inline.contains(.italic) || inline.contains(.alt) { traits.insert(.italic) }
        if !traits.isEmpty {
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits)),
                          size: font.pointSize) ?? font
        }
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if inline.contains(.code) {
            attributes[.foregroundColor] = theme.codeColor
            attributes[.backgroundColor] = theme.tintColor
        }
        if inline.contains(.strike) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if inline.contains(.link) { attributes[.foregroundColor] = theme.linkColor }
        if inline.contains(.alt) || inline.contains(.marker) { attributes[.foregroundColor] = theme.mutedColor }
        if inline.contains(.done) { attributes[.foregroundColor] = theme.doneColor }
        if inline.contains(.triangle) {
            attributes[.font] = NSFont.systemFont(ofSize: em(0.72))
            attributes[.baselineOffset] = em(0.08)
        }
        text.addAttributes(attributes, range: range)
    }

    // a block with no width set lays its text out zero wide
    private static func block() -> NSTextBlock {
        let block = NSTextBlock()
        block.setValue(100, type: .percentageValueType, for: .width)
        return block
    }

    private mutating func quote(_ id: Int) -> NSTextBlock {
        if let quote = quotes[id] { return quote }
        let quote = Self.block()
        quote.setWidth(3 * theme.zoom, type: .absoluteValueType, for: .border, edge: .minX)
        quote.setBorderColor(theme.accentColor, for: .minX)
        quote.setWidth(em(1), type: .absoluteValueType, for: .padding, edge: .minX)
        quotes[id] = quote
        return quote
    }

    // a block paints its background over its margin, so the space above a quote or a code box is an outer block's
    private mutating func gap(_ id: Int, _ height: CGFloat) -> NSTextBlock {
        let gap = Self.block()
        gap.setWidth(height, type: .absoluteValueType, for: .margin, edge: .minY)
        gaps[id] = gap
        return gap
    }

    private mutating func box(_ id: Int, indent: CGFloat) -> NSTextBlock {
        if let box = boxes[id] { return box }
        let box = Self.block()
        box.backgroundColor = theme.tintColor
        box.setWidth(10 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .minY)
        box.setWidth(10 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .maxY)
        box.setWidth(14 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .minX)
        box.setWidth(14 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .maxX)
        box.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
        boxes[id] = box
        return box
    }

    private func rule() -> NSTextBlock {
        let rule = Self.block()
        rule.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
        rule.setBorderColor(theme.ruleColor, for: .maxY)
        return rule
    }

    func measure(_ text: NSAttributedString, in cell: Block.Cell) { tables[cell.table]?.measure(text, column: cell.column) }

    private mutating func cell(_ cell: Block.Cell, margin: CGFloat, indent: CGFloat) -> NSTextTableBlock {
        let table = tables[cell.table] ?? {
            let table = MarkdownTable(columns: cell.columns, zoom: theme.zoom)
            table.setWidth(margin, type: .absoluteValueType, for: .margin, edge: .minY)
            table.setWidth(indent, type: .absoluteValueType, for: .margin, edge: .minX)
            return table
        }()
        tables[cell.table] = table
        table.rows = max(table.rows, cell.row + 1)
        let block = NSTextTableBlock(table: table, startingRow: cell.row, rowSpan: 1, startingColumn: cell.column, columnSpan: 1)
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setBorderColor(theme.ruleColor)
        block.setWidth(5 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .minY)
        block.setWidth(5 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .maxY)
        block.setWidth(12 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(12 * theme.zoom, type: .absoluteValueType, for: .padding, edge: .maxX)
        if cell.row == 0 { block.backgroundColor = theme.tintColor }
        return block
    }
}

/// MarkdownPicture is one shown picture at its natural size, scaled down to fit the row it sits in, so a narrower page
/// lays it out smaller without drawing the text again.
private final class MarkdownPicture: NSTextAttachment {
    private let natural: NSSize

    init(_ image: CGImage, zoom: Double) {
        natural = NSSize(width: CGFloat(image.width) * zoom, height: CGFloat(image.height) * zoom)
        super.init(data: nil, ofType: nil)
        self.image = NSImage(cgImage: image, size: natural)
    }

    required init?(coder: NSCoder) { nil }

    override func attachmentBounds(for _: NSTextContainer?, proposedLineFragment fragment: NSRect, glyphPosition _: NSPoint,
                                   characterIndex _: Int) -> NSRect {
        let scale = natural.width > 0 && fragment.width > 0 ? min(1, fragment.width / natural.width) : 1
        return NSRect(x: 0, y: 0, width: natural.width * scale, height: natural.height * scale)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
