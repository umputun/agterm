import Foundation
import Testing
@testable import agtermCore

struct TextPageTests {
    @Test func theTextStaysInertAndThePolicyLoadsNothing() {
        let source = "</pre><script>alert(1)</script> <img src=x onerror=y> <iframe src=a> & \"q\" 'a'"
        let html = TextPage.html(text: source, language: "swift", line: 3, style: "p{}")

        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img"))
        #expect(!html.contains("<iframe"))
        #expect(html.contains("&lt;/pre&gt;&lt;script&gt;alert(1)&lt;/script&gt; &lt;img src=x onerror=y&gt; &lt;iframe src=a&gt; &amp; &quot;q&quot; &#39;a&#39;"))
        #expect(html.contains(#"content="default-src 'none'; style-src 'unsafe-inline'""#))
        #expect(!html.contains("img-src"))
        #expect(html.contains(#"<div id="agterm-text" hidden data-language="swift" data-line="3">"#))
        #expect(html.contains("<style>p{}</style>"))
    }

    @Test func aPageCarriesItsSearchWithTheQueryEscaped() {
        let html = TextPage.html(text: "a", language: nil, line: nil, style: "",
                                 search: TextPage.SearchState(query: #""><x>"#, revision: 4, current: 2))

        #expect(html.contains(#"<div id="agterm-text" hidden data-revision="4" data-query="&quot;&gt;&lt;x&gt;" data-current="2">"#))
    }
}
