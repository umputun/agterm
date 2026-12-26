import Foundation

/// MarkdownAssets is the renderers markdown, text and review pages run and the stylesheets they wear, read once from
/// the bundle's `markdown` and `review` folders. A missing file reads as empty, which leaves the page blank rather than failing.
struct MarkdownAssets: Sendable {
    static let shared = MarkdownAssets(bundle: .main)

    /// script is markdown-it, highlight.js and the page's own render.js, in the order they depend on each other.
    let script: String
    let style: String
    /// textScript is highlight.js and text.js, with no markdown parser; textStyle is the markdown stylesheet
    /// with text.css over it, for the theme colors and highlight rules both pages share.
    let textScript: String
    let textStyle: String
    /// reviewScript is both libraries and the review page's own scripts, reviewStyle its rules over the markdown stylesheet.
    let reviewScript: String
    let reviewStyle: String

    init(bundle: Bundle) {
        func read(_ name: String, _ ext: String, in folder: String = "markdown") -> String {
            guard let url = bundle.url(forResource: name, withExtension: ext, subdirectory: folder) else { return "" }
            return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        script = ["markdown-it-14.1.0.min", "highlight-11.11.1.min", "render"].map { read($0, "js") }.joined(separator: ";\n")
        style = read("page", "css")
        textScript = ["highlight-11.11.1.min", "text"].map { read($0, "js") }.joined(separator: ";\n")
        textStyle = style + "\n" + read("text", "css")
        let libraries = ["markdown-it-14.1.0.min", "highlight-11.11.1.min"].map { read($0, "js") }
        reviewScript = (libraries + ["shared", "document", "diff", "render"].map { read($0, "js", in: "review") }).joined(separator: ";\n")
        reviewStyle = style + "\n" + read("review", "css", in: "review")
    }
}
