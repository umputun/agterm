import Testing
@testable import agtermCore

struct PaletteSearchKeysTests {
    private struct Row: Equatable {
        let title: String
        var subtitle: String?
        var search: String?
    }

    private static func rank(_ query: String, _ rows: [Row]) -> [String] {
        pickRank(query: query, items: rows, label: \.title, search: \.search).map(\.title)
    }

    // pins the confirm-row trap: "cannot be undone" matched the refusal query "no" and left the destructive
    // row alone and preselected for Return.
    @Test func refusalQueryLeavesNoRowInACallerSuppliedConfirm() {
        let rows = [Row(title: "Confirm", subtitle: "cannot be undone"), Row(title: "Cancel")]
        #expect(Self.rank("no", rows).isEmpty)
    }

    @Test func pickSearchTextMatchesWholeTermsAndRanksBelowTheLabel() {
        let rows = [
            Row(title: "notes", subtitle: "worked on abc", search: "a long text with a b c scattered, agm"),
            Row(title: "agterm", search: "worked on abc parser"),
            Row(title: "abcde-tool")
        ]

        #expect(Self.rank("abc", rows) == ["abcde-tool", "agterm"])
        #expect(Self.rank("agterm parser", rows) == ["agterm"])
        #expect(Self.rank("agm", rows) == ["agterm", "notes"])
    }
}
