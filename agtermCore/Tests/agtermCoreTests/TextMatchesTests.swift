import Foundation
import Testing
@testable import agtermCore

struct TextMatchesTests {
    @Test(arguments: [("x err\nan error\nlast err", 0, "or error\n", "error"), ("a error\nb error\nc", 3, "error\nerror", "ERROR"),
                      ("error error", 2, " error", "error"), ("a\nb\nc", 2, "\nb\nc", "b\nc")])
    func anEditFindsWhatAFreshSearchFinds(old: String, cut: Int, appended: String, query: String) {
        var matches = TextMatches(query: query, in: NSString(string: old))
        let text = NSString(string: String(old.utf16.dropFirst(cut))! + appended)

        matches.apply(cut: cut, appendedFrom: text.length - appended.utf16.count, in: text)

        #expect(matches == TextMatches(query: query, in: text))
    }

    @Test func aDecomposedLetterIsNotTheComposedOne() {
        #expect(TextMatches(query: "\u{E9}", in: NSString(string: "\u{E9} e\u{301} \u{C9}")).matches.count == 2)
    }

    @Test func theCurrentMatchStaysOnItsOccurrence() {
        var matches = TextMatches(query: "e", in: NSString(string: "e1\ne2\ne3\n"))
        matches.current = 1
        let text = NSString(string: "e2\ne3\ne4\n")

        matches.apply(cut: 3, appendedFrom: 6, in: text)

        #expect(matches.current == 0)
        #expect(matches.matches == [0..<1, 3..<4, 6..<7])
    }
}
