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

    @Test func aPatchListsEachOfItsFilesWhereItStarts() {
        let patch = """
            diff --git "a/caf\\303\\251 old.txt" "b/caf\\303\\251.txt"
            similarity index 90%
            rename from "caf\\303\\251 old.txt"
            rename to "caf\\303\\251.txt"
            diff --git a/logo.png b/logo.png
            Binary files a/logo.png and b/logo.png differ
            diff --git a/gone.sql b/gone.sql
            --- a/gone.sql
            +++ /dev/null
            @@ -1,2 +0,0 @@
            --- a comment in the file
            -select 1;
            --- plain.txt\t2026-01-01
            +++ plain.txt\t2026-01-02
            @@ -1 +1 @@
            -a
            +b
            """
        #expect(TextPage.diffSections(in: patch).map { "\($0.line) \($0.path)" } == ["0 café.txt", "4 logo.png", "6 gone.sql", "12 plain.txt"])
    }

    @Test func aPatchCutShortKeepsEveryChangeInsideItsRows() {
        let patch = """
            --- a/x.swift
            +++ b/x.swift
            @@ -1,3 +1,3 @@
             let a = 1

            -let b = 2
            +let b = 3
            \\ No newline at end of file
            @@ -9,3 +9,9 @@
            -old
            """
        let layout = TextPage.diffLayout(patch, languages: TextPage.diffLanguages(in: patch))

        #expect(layout?.changes == [5...6, 9...9])
        #expect(layout?.bands.map(\.rows) == [5...5, 6...6, 9...9])
        #expect(layout?.sides == [DiffLayout.Side(language: "swift", old: [3, 4, 5], new: [3, 4, 6]),
                                  DiffLayout.Side(language: "swift", old: [9], new: [])])
    }
}
