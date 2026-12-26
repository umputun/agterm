import Foundation
import Testing
@testable import agtermCore

struct ReviewHtmlTests {
    @Test func elementsNameTheirSourceLines() throws {
        let source = """
        <!doctype html>\r
        <!-- <p>\r
        not a tag --><style>a::before { content: "<p>" }\r
        </style>\r
        <div title="a > b"\r
             class=x>\r
        <script>if (a < b) document.write("</p><p>")\r
        </script><p>one\r
        <p>two</p>\r
        <br/><template><i>\r
        </i></template><svg><path d="M0"/><g>\r
        </g></svg>\r
        </div>
        """
        let page = ReviewHtml(source, nonce: "n")
        var found: [String] = []
        for (index, anchor) in page.anchors.enumerated() {
            let mark = " \(ReviewHtml.attribute)=\"\(index)\""
            let at = try #require(page.text.range(of: mark))
            let name = page.text[..<at.lowerBound].split(separator: "<").last.map(String.init) ?? ""
            found.append("\(name) \(anchor.first)-\(anchor.tagEnd) \(anchor.last.map(String.init) ?? "-")")
        }
        #expect(found == ["style 3-3 4", "div 5-6 13", "script 7-7 8", "p 8-8 -", "p 9-9 9", "br 10-10 -", "svg 11-11 12", "path 11-11 -",
                          "g 11-11 12"])
        var plain = page.text
        for index in page.anchors.indices {
            plain = plain.replacingOccurrences(of: " \(ReviewHtml.attribute)=\"\(index)\"", with: "")
                .replacingOccurrences(of: "<!--\(ReviewHtml.end(index, nonce: "n"))-->", with: "")
        }
        #expect(plain == source.replacingOccurrences(of: "\r\n", with: "\n"))
    }
}
