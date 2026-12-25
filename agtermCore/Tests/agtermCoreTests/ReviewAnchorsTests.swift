import Testing
@testable import agtermCore

struct ReviewAnchorsTests {
    private let patch = ReviewPatch("""
        diff --git a/a.go b/a.go
        --- a/a.go
        +++ b/a.go
        @@ -1,4 +1,4 @@
         one
        -two
        +TWO
         three
         four
        @@ -20,2 +20,3 @@
         twenty
        +added
         last
        diff --git a/b.sql b/b.sql
        --- a/b.sql
        +++ b/b.sql
        @@ -1,2 +1,1 @@
        --- a comment
         select 1

        """)

    @Test func aRowNamesTheLineItShows() {
        #expect(patch.anchor(atRow: 5) == ReviewAnchor(path: "a.go", side: .old, lines: ReviewLines(2, 2)))
        #expect(patch.anchor(atRow: 6) == ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(2, 2)))
        #expect(patch.anchor(atRow: 11) == ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(21, 21)))
        #expect(patch.anchor(atRow: 12) == ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(22, 22)))
        #expect(patch.anchor(atRow: 17) == ReviewAnchor(path: "b.sql", side: .old, lines: ReviewLines(1, 1)))
        #expect(patch.anchor(atRow: 9) == nil)
    }

    @Test func aShortViewKeepsTheNumbersOfALaterHunk() throws {
        let view = ReviewPatch(patch.view(context: 3))
        let added = try #require(view.file("a.go")?.lines.last { $0.kind == .added })
        #expect(view.anchor(atRow: added.row) == ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(21, 21)))
    }

    @Test func aPlaceOutsideThePatchIsRefused() {
        let content = ReviewContent.patch(patch)
        #expect(content.problem(with: ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(20, 22))) == nil)
        #expect(content.problem(with: ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(4, 20))) != nil)
        #expect(content.problem(with: ReviewAnchor(path: "b.sql", side: .new, lines: ReviewLines(2, 2))) != nil)
    }
}
