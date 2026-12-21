import Foundation
import Testing
@testable import agtermCore

struct MarkdownFoldsTests {
    // a tag taken for a section when it is not one hides the rest of the page
    @Test func onlyRealSectionMarkupFolds() {
        let html = "</details>\n<pre>\n<details>\n</pre>\n<p><details></p>\n"
        #expect(MarkdownDisclosure.tokens("<!-- <details> -->\n" + html, depth: 0, awaiting: false) == [.text(html.trimmingCharacters(in: .newlines))])
        #expect(MarkdownDisclosure.tokens("</p>\n<DETAILS class=\"open\"><summary>A <b>b</b> &lt;c&gt;</summary>raw</details>", depth: 0, awaiting: false)
            == [.text("</p>"), .open(expanded: false), .summary("A b <c>"), .text("raw"), .close])
        #expect(MarkdownDisclosure.tokens("<details open>\n<!-- <details> -->\n</details>", depth: 0, awaiting: false)
            == [.open(expanded: true), .close])
        #expect(MarkdownDisclosure.tokens("<details><summary>S</details>", depth: 0, awaiting: false)
            == [.open(expanded: false), .summary("S"), .close])
        #expect(MarkdownDisclosure.tokens("<details><summary>A <!-- </details> -->b</summary>c</details>", depth: 0, awaiting: false)
            == [.open(expanded: false), .summary("A b"), .text("c"), .close])
        #expect(MarkdownDisclosure.withoutComments("a<!-- b --> c <!-- never closed") == "a c <!-- never closed")
    }
}
