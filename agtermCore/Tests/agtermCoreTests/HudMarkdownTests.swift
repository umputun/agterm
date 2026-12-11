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

    @Test func aLinkTargetIsAlwaysPrintableAscii() throws {
        let url = try #require(URL(string: "https://example.com/a%1Bb"))

        #expect(HudMarkdown.linkTarget(url) == "https://example.com/a%1Bb")
        #if canImport(Darwin)
        #expect(styled("[x](https://example.com/%D1%84)")[0].first?.link == "https://example.com/%D1%84")
        #endif
    }

    #if canImport(Darwin)

    @Test func aPanelDrawsEveryWordInsideItsBox() throws {
        let message = """
            # Deploy *report*

            All **services** are `up`, ~~none~~ failed; see [the dashboard](https://example.com/d).

            1. first step that is much longer than the panel is wide
               - nested
            2. 日本語の長い行は幅が二倍になるので折り返しが必要です

            > quoted

            ---

            | host | load |
            |------|------|
            | web1 | 0.5  |

            ```
            make    test
            ```
            """
        let spec = HudSpec(message: message, detail: "a dim detail", spinner: .allCases.first, markdown: true)
        let grid = (columns: 34, rows: 40)
        let body = HudLayout.renderedBody(for: spec, grid: grid, ownerPid: 1).split(separator: "\n", omittingEmptySubsequences: false)
        let shown = body.dropFirst().map { TerminalText.strippingEscapes(String($0)) }

        #expect(shown.allSatisfy { HudMarkdown.width([HudMarkdown.Run(text: $0, style: [])]) <= grid.columns })
        let text = shown.joined(separator: " ")
        for word in ["Deploy", "report", "services", "up", "none", "dashboard", "first", "longer", "wide", "nested", "quoted",
                     "host", "load", "web1", "0.5", "make    test", "dim"] {
            #expect(text.contains(word))
        }
        let unwrapped = shown.map { $0.trimmingCharacters(in: .whitespaces) }.joined()
        #expect(unwrapped.contains("日本語の長い行は幅が二倍になるので折り返しが必要です"))

        let short = HudLayout.renderedBody(for: spec, grid: (columns: 34, rows: 8), ownerPid: 1)
        #expect(short.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().dropLast().count <= 8)
    }

    @Test func decodedControlCharactersAreNeutralized() {
        #expect(plain("x &#27;[31m y") == ["x \u{FFFD}[31m y"])
        #expect(plain("a&#10;b") == ["a\u{FFFD}b"])
        #expect(plain("a&#9;b") == ["a b"])
    }

    #endif

}
