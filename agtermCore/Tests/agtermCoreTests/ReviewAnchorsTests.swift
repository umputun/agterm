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

    @Test func aLineOfAReviewedDiffNamesTheLineOfItsFile() throws {
        let diff = ReviewDiff(patch), places = ReviewPlaces(diff: diff)
        let shown = diff.text.components(separatedBy: "\n")
        for (text, path, side, line) in [("two", "a.go", ReviewSide.old, 2), ("TWO", "a.go", .new, 2), ("last", "a.go", .new, 22),
                                         ("-- a comment", "b.sql", .old, 1), ("select 1", "b.sql", .new, 1)] {
            let row = try #require(shown.firstIndex(of: text))
            let anchor = ReviewAnchor(path: path, side: side, lines: ReviewLines(line, line))
            #expect(places.anchor(at: row) == anchor)
            #expect(places.lines(of: anchor) == row...row)
        }
    }

    @Test func aLineANoteIsOnIsNeverLeftOut() throws {
        let lines = (1...40).map { " line \($0)" }
        let diff = ReviewDiff(ReviewPatch("diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,40 +1,41 @@\n+new\n" + lines.joined(separator: "\n") + "\n"))
        let note = ReviewAnchor(path: "a", side: .new, lines: ReviewLines(30, 30))
        let row = try #require(ReviewPlaces(diff: diff).lines(of: note)).lowerBound
        #expect(diff.gaps(in: 0, whole: false).contains { $0.lines.contains(row) })
        let gaps = diff.gaps(in: 0, whole: false, around: [note])
        #expect(!gaps.contains { $0.lines.contains(row) })
        #expect(gaps.map(\.count).reduce(0, +) == 36)
    }

    @Test(arguments: [
        "diff --cc a b\nindex 1,2..0\n--- a/a b\n+++ b/a b\n@@@ -1,1 -1,1 +1,4 @@@\n++<<<<<<< HEAD\n +Y\n",
        "* Unmerged path a b\n"
    ]) func aConflictedFileSaysItsChangesAreNotShown(conflict: String) {
        let other = "diff --git a/c b/c\n--- a/c\n+++ b/c\n@@ -1 +1 @@\n-x\n+y\n"
        for text in [conflict + other, other + conflict] {
            let files = ReviewDiff(ReviewPatch(text)).files
            #expect(Set(files.map(\.path)) == ["a b", "c"])
            #expect(files.first { $0.path == "a b" }.map { $0.lines.isEmpty && !$0.facts.isEmpty } == true)
        }
    }

    @Test func aShortViewKeepsTheNumbersOfALaterHunk() throws {
        let view = ReviewPatch(patch.view(context: 3))
        let added = try #require(view.files.first?.lines.last { $0.kind == .added })
        #expect(view.anchor(atRow: added.row) == ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(21, 21)))
    }

    @Test func aPlaceOutsideThePatchIsRefused() {
        let content = ReviewContent.patch(patch)
        #expect(content.problem(with: ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(20, 22))) == nil)
        #expect(content.problem(with: ReviewAnchor(path: "a.go", side: .new, lines: ReviewLines(4, 20))) != nil)
        #expect(content.problem(with: ReviewAnchor(path: "b.sql", side: .new, lines: ReviewLines(2, 2))) != nil)
    }

    @Test func aFileThatBecameALinkTakesNotesOnBothSides() {
        let patch = ReviewPatch("""
            diff --git a/conf b/conf
            deleted file mode 100644
            --- a/conf
            +++ /dev/null
            @@ -1,2 +0,0 @@
            -one
            -two
            diff --git a/conf b/conf
            new file mode 120000
            --- /dev/null
            +++ b/conf
            @@ -0,0 +1 @@
            +shared/conf

            """)
        let content = ReviewContent.patch(patch), places = ReviewPlaces(diff: ReviewDiff(patch))
        let old = ReviewAnchor(path: "conf", side: .old, lines: ReviewLines(2, 2))
        let new = ReviewAnchor(path: "conf", side: .new, lines: ReviewLines(1, 1))
        for (anchor, row) in [(old, 1), (new, 2)] {
            #expect(content.problem(with: anchor) == nil)
            #expect(places.lines(of: anchor) == row...row)
        }
        #expect(content.order(old, new) && !content.order(new, old))
    }

    @Test func aNoteOnANewerLongerTextHasNoPlaceInTheOldOne() {
        let places = ReviewPlaces(blocks: [ReviewLines(1, 2), nil], source: ["a", "b", "c"])
        #expect(places.lines(of: ReviewAnchor(lines: ReviewLines(2, 2))) == 0...0)
        #expect(places.lines(of: ReviewAnchor(lines: ReviewLines(2, 9))) == nil)
        #expect(places.lines(of: ReviewAnchor(lines: ReviewLines(9, 9))) == nil)
    }
}
