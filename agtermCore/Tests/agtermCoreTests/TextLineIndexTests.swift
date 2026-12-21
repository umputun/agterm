import Foundation
import Testing
@testable import agtermCore

struct TextLineIndexTests {
    @Test(arguments: [("one\ntwo\nthree\n", 4, "four\nfive"), ("one\ntwo\nthr", 0, "ee\nfour\n"), ("one\ntwo\n", 6, "three"),
                      ("one\ntwo\n", 8, "\n\nx")])
    func anEditIndexesAsAFreshTextDoes(old: String, cut: Int, appended: String) {
        var index = TextLineIndex(NSString(string: old))
        let text = NSString(string: String(old.utf16.dropFirst(cut))! + appended)

        index.apply(cut: cut, appendedFrom: text.length - appended.utf16.count, in: text)

        #expect(index == TextLineIndex(text))
    }
}
