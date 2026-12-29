import Foundation

/// MarkdownLink is what a click on a markdown page's link does, decided by `render.js`'s rules so both renderers
/// follow the same links. Any other destination stays text.
public enum MarkdownLink: Equatable, Sendable {
    /// web is an http(s) address, handed to the browser after the user confirms it.
    case web(URL)
    /// fragment scrolls the shown document to the heading `slug` names, to the top when it is empty.
    case fragment(String)
    /// document is a file beside the shown one, `path` relative to its folder and decoded; the page judges the file again
    /// before it is read.
    case document(path: String, fragment: String?)

    /// Reach is which neighbouring files a page's links may open: `markdown` ones on a page with a link grant, `any` in a
    /// Files page's folder.
    public enum Reach: Sendable { case none, markdown, any }

    /// init classifies `href`, a destination as the parser hands it over, percent-encoded as markdown-it encodes an
    /// `href`. Nil leaves the link as text.
    public init?(_ href: String, links: Reach) {
        if let scheme = Self.scheme(href) {
            guard ["http", "https"].contains(scheme), href.dropFirst(scheme.count + 1).hasPrefix("//"),
                  let url = URL(string: href) else { return nil }
            self = .web(url)
            return
        }
        if href.hasPrefix("#") {
            guard !href.dropFirst().contains("#") else { return nil }
            self = .fragment(String(href.dropFirst()).removingPercentEncoding ?? String(href.dropFirst()))
            return
        }
        let path = String(href.prefix { $0 != "?" && $0 != "#" })
        let lower = path.lowercased()
        guard links != .none, !path.isEmpty, !href.hasPrefix("/"), !href.contains("\\"),
              links == .any || lower.hasSuffix(".md") || lower.hasSuffix(".markdown"),
              let decoded = path.removingPercentEncoding else { return nil }
        let fragment = href.firstIndex(of: "#").map { String(href[href.index(after: $0)...]) }
        self = .document(path: decoded, fragment: fragment.map { $0.removingPercentEncoding ?? $0 })
    }

    /// resolved is a document link's file joined to `shown`'s folder and normalized without reading the filesystem;
    /// the page's grant still judges it.
    public static func resolved(_ path: String, from shown: String) -> String {
        LinkPolicy.lexicallyNormalizedAbsolutePath(URL(fileURLWithPath: shown).deletingLastPathComponent().path + "/" + path)
    }

    /// slugs names each heading of a page, in document order, as `render.js` names its heading ids: lowercased,
    /// letters, numbers, `_` and `-` kept per code point, whitespace turned into `-`, a repeat numbered.
    public static func slugs(_ headings: [String]) -> [String] {
        var used = Set<String>(), next: [String: Int] = [:]
        return headings.map { heading in
            var base = ""
            for scalar in trimmed(heading).lowercased().unicodeScalars where kept(scalar) {
                base.unicodeScalars.append(isSpace(scalar) ? "-" : scalar)
            }
            var slug = base
            if used.contains(slug) {
                var n = next[base] ?? 1
                while used.contains("\(base)-\(n)") { n += 1 }
                slug = "\(base)-\(n)"
                next[base] = n + 1
            }
            used.insert(slug)
            return slug
        }
    }

    private static func scheme(_ href: String) -> String? {
        guard let colon = href.firstIndex(of: ":") else { return nil }
        let scheme = href[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+.-".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }

    // JavaScript's `\s`, which `trim()` and the slug's whitespace test use
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF].contains(scalar.value)
            || (0x2000...0x200A).contains(scalar.value)
    }

    private static func kept(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber: true
        default: isSpace(scalar) || scalar == "_" || scalar == "-"
        }
    }

    private static func trimmed(_ text: String) -> String {
        var scalars = Substring(text).unicodeScalars
        while let first = scalars.first, isSpace(first) { scalars.removeFirst() }
        while let last = scalars.last, isSpace(last) { scalars.removeLast() }
        return String(scalars)
    }
}
