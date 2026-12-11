import Foundation
import Testing
@testable import agtermCore

struct HudMarkdownTests {
    // the markdown renderer is Foundation's, Darwin only; the run, wrap and SGR tests below it run everywhere
    #if canImport(Darwin)
    private func plain(_ source: String) -> [String] {
        HudMarkdown.lines(source).map { line in
            line.kind == .rule ? line.lead + "<rule>" : line.lead + line.runs.map(\.text).joined()
        }
    }

    private func styled(_ source: String) -> [[HudMarkdown.Run]] {
        HudMarkdown.lines(source).map(\.runs)
    }

    #endif

    #if canImport(Darwin)

    #endif

    @Test func aLinkTargetIsAlwaysPrintableAscii() throws {
        let url = try #require(URL(string: "https://example.com/a%1Bb"))

        #expect(HudMarkdown.linkTarget(url) == "https://example.com/a%1Bb")
        #if canImport(Darwin)
        #expect(styled("[x](https://example.com/%D1%84)")[0].first?.link == "https://example.com/%D1%84")
        #endif
    }

    #if canImport(Darwin)

    #endif

    #if canImport(Darwin)

    @Test func decodedControlCharactersAreNeutralized() {
        #expect(plain("x &#27;[31m y") == ["x \u{FFFD}[31m y"])
        #expect(plain("a&#10;b") == ["a\u{FFFD}b"])
        #expect(plain("a&#9;b") == ["a b"])
    }

    #endif

    #if canImport(Darwin)
    #endif
}
