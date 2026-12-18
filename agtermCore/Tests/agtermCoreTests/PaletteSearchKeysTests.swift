import Testing
@testable import agtermCore

struct PaletteSearchKeysTests {
    private struct Row: Equatable {
        let title: String
        var search: String?
    }

    @Test func pickSearchTextMatchesWholeTermsAndRanksBelowTheLabel() {
        let rows = [
            Row(title: "notes", search: "a long text with a b c scattered, agm"),
            Row(title: "agterm", search: "worked on abc parser"),
            Row(title: "abcde-tool")
        ]
        let rank = { (query: String) in
            pickRank(query: query, items: rows, label: \.title, search: \.search).map(\.title)
        }

        #expect(rank("abc") == ["abcde-tool", "agterm"])
        #expect(rank("agterm parser") == ["agterm"])
        #expect(rank("agm") == ["agterm", "notes"])
    }
}
