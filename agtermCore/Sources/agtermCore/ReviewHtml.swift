import Foundation

/// ReviewHtml marks a reviewed HTML page so that an element drawn from it names its source lines. It reads tags the way
/// a browser's tokenizer does and changes nothing else; what the page may do is limited by the web view showing it.
public struct ReviewHtml: Sendable {
    /// Anchor is the source lines of one start tag. Its element carries the anchor's index in `attribute`.
    public struct Anchor: Equatable, Sendable {
        public let first: Int
        /// tagEnd is the line the start tag itself ends on.
        public let tagEnd: Int
        /// last is the line of the matching end tag, nil without one. It holds only when the browser closed the element
        /// there too: `end(_:nonce:)` marks the spot, and every anchor before `next` has to be inside the element.
        public internal(set) var last: Int?
        /// next is the first anchor after the end tag.
        public internal(set) var next = 0
    }

    public static let attribute = "data-agterm-anchor"

    /// text is the page with its marks.
    public let text: String
    public let anchors: [Anchor]

    /// end is the comment put after the end tag of anchor `index`; `nonce` keeps the page from writing one itself.
    public static func end(_ index: Int, nonce: String) -> String { "\(nonce)-\(index)" }

    public init(_ source: String, nonce: String) {
        var scan = Scan(source: Array(TextPage.normalizingBreaks(source).utf8), nonce: nonce)
        scan.run()
        text = String(decoding: scan.out, as: UTF8.self)
        anchors = scan.anchors
    }

    private struct Scan {
        let source: [UInt8]
        let nonce: String
        var out: [UInt8] = []
        var anchors: [Anchor] = []
        private var at = 0
        private var line = 1
        private var copied = 0
        private var open: [(name: String, anchor: Int?)] = []
        private var openCount: [String: Int] = [:]

        private static let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
        private static let raw: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes"]

        init(source: [UInt8], nonce: String) {
            self.source = source
            self.nonce = nonce
        }

        mutating func run() {
            out.reserveCapacity(source.count * 5 / 4)
            while let start = source[at...].firstIndex(of: UInt8(ascii: "<")) {
                advance(to: start)
                step()
            }
            out.append(contentsOf: source[copied...])
        }

        private mutating func step() {
            let next = at + 1 < source.count ? source[at + 1] : 0
            if Self.isLetter(next) { return startTag() }
            if next == UInt8(ascii: "/") {
                let letter = at + 2 < source.count && Self.isLetter(source[at + 2])
                return letter ? endTag() : skip(past: ">")
            }
            guard next == UInt8(ascii: "!") || next == UInt8(ascii: "?") else { return advance(to: at + 1) }
            if starts("<!--") { return comment() }
            skip(past: starts("<![CDATA[") && isForeign ? "]]>" : ">")
        }

        private mutating func comment() {
            for short in ["<!-->", "<!--->"] where starts(short) { return advance(to: at + short.utf8.count) }
            var end = at + 4
            while end < source.count {
                if starts("-->", at: end) { return advance(to: end + 3) }
                if starts("--!>", at: end) { return advance(to: end + 4) }
                end += 1
            }
            advance(to: source.count)
        }

        private mutating func startTag() {
            let first = line, name = name(from: at + 1)
            // a tag the text ends inside draws nothing
            guard let tag = tagEnd(from: at + 1 + name.utf8.count) else { return advance(to: source.count) }
            let foreign = isForeign || ["svg", "math"].contains(name)
            // the browser keeps what a template holds out of the page
            var anchor: Int?
            if name != "template", openCount["template", default: 0] == 0 {
                let index = anchors.count
                insert(" \(attribute)=\"\(index)\"", at: at + 1 + name.utf8.count)
                advance(to: tag.end)
                anchors.append(Anchor(first: first, tagEnd: line))
                anchor = index
            } else {
                advance(to: tag.end)
            }
            // html ignores the slash of `<div/>`, svg does not
            guard !Self.void.contains(name), !(tag.closed && foreign) else { return }
            open.append((name, anchor))
            openCount[name, default: 0] += 1
            guard !foreign else { return }
            if name == "plaintext" { return advance(to: source.count) }
            if Self.raw.contains(name) { skipRaw(name) }
        }

        private mutating func endTag() {
            let name = name(from: at + 2)
            guard let tag = tagEnd(from: at + 2 + name.utf8.count) else { return advance(to: source.count) }
            advance(to: tag.end)
            guard openCount[name, default: 0] > 0 else { return }
            while let last = open.last {
                // an end tag inside a template closes nothing outside it
                if last.name == "template", name != "template" { return }
                open.removeLast()
                openCount[last.name, default: 0] -= 1
                guard last.name == name else { continue }
                guard let anchor = last.anchor else { return }
                anchors[anchor].last = line
                anchors[anchor].next = anchors.count
                return insert("<!--\(ReviewHtml.end(anchor, nonce: nonce))-->", at: at)
            }
        }

        private mutating func skipRaw(_ name: String) {
            let close = Array("</\(name)".utf8)
            var end = at
            while let found = source[end...].firstIndex(of: UInt8(ascii: "<")) {
                let after = found + close.count
                if after <= source.count, zip(source[found..<after], close).allSatisfy({ Self.lower($0) == $1 }),
                   after == source.count || Self.isSpace(source[after]) || [UInt8(ascii: "/"), UInt8(ascii: ">")].contains(source[after]) {
                    return advance(to: found)
                }
                end = found + 1
            }
            advance(to: source.count)
        }

        /// tagEnd reads a tag's attributes from `start`, where only a quoted value may hold a `>`.
        private func tagEnd(from start: Int) -> (end: Int, closed: Bool)? {
            var index = start
            while index < source.count {
                switch source[index] {
                case UInt8(ascii: ">"): return (index + 1, source[index - 1] == UInt8(ascii: "/"))
                case UInt8(ascii: "/"), 0x20, 0x09, 0x0A, 0x0C: index += 1
                default:
                    // an attribute's first character is part of its name, even `=` or a quote
                    index += 1
                    while index < source.count, !Self.isSpace(source[index]), !Array("/>=".utf8).contains(source[index]) { index += 1 }
                    var value = index
                    while value < source.count, Self.isSpace(source[value]) { value += 1 }
                    guard value < source.count, source[value] == UInt8(ascii: "=") else { continue }
                    value += 1
                    while value < source.count, Self.isSpace(source[value]) { value += 1 }
                    guard value < source.count else { return nil }
                    if source[value] == UInt8(ascii: "\"") || source[value] == UInt8(ascii: "'") {
                        guard let quote = source[(value + 1)...].firstIndex(of: source[value]) else { return nil }
                        index = quote + 1
                    } else {
                        while value < source.count, !Self.isSpace(source[value]), source[value] != UInt8(ascii: ">") { value += 1 }
                        index = value
                        // a slash ending an unquoted value belongs to it
                        if index < source.count, source[index] == UInt8(ascii: ">") { return (index + 1, false) }
                    }
                }
            }
            return nil
        }

        // the content of svg and math is read as xml-like, except where html may stand in it again
        private var isForeign: Bool {
            guard openCount["svg", default: 0] + openCount["math", default: 0] > 0 else { return false }
            for element in open.reversed() {
                if ["foreignobject", "desc", "title", "annotation-xml"].contains(element.name) { return false }
                if ["svg", "math"].contains(element.name) { return true }
            }
            return false
        }

        private func name(from start: Int) -> String {
            var end = start
            while end < source.count, !Self.isSpace(source[end]), !Array("/>".utf8).contains(source[end]) { end += 1 }
            return String(decoding: source[start..<end].map(Self.lower), as: UTF8.self)
        }

        private func starts(_ text: String, at index: Int? = nil) -> Bool { source[(index ?? at)...].starts(with: Array(text.utf8)) }

        private mutating func skip(past text: String) {
            var end = at
            while end < source.count, !starts(text, at: end) { end += 1 }
            advance(to: min(source.count, end + text.utf8.count))
        }

        private mutating func advance(to end: Int) {
            line += source[at..<end].count { $0 == 0x0A }
            at = end
        }

        private mutating func insert(_ mark: String, at index: Int) {
            out.append(contentsOf: source[copied..<index])
            out.append(contentsOf: Array(mark.utf8))
            copied = index
        }

        private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(lower(byte)) }
        private static func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0C].contains(byte) }
        private static func lower(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }
    }
}
