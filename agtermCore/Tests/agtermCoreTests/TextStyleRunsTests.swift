import Testing
@testable import agtermCore

struct TextStyleRunsTests {
    @Test func theShownTextIsWhatTheEscapeStripperLeaves() {
        let raw = "a\u{1B}[31mred\u{1B}[0m\r\nb\u{1B}[>4;1mc\u{1B}]8;;https://x\u{07}link\u{1B}]8;;\u{07}\rd\u{1B}(Be\u{1B}Pq\u{1B}\u{1B}x\u{1B}\\f"
        let styled = StyledText.parse(raw)

        #expect(styled.plain == TerminalText.strippingEscapes("a\u{1B}[31mred\u{1B}[0m\nb\u{1B}[>4;1mc\u{1B}]8;;https://x\u{07}link\u{1B}]8;;\u{07}\nd\u{1B}(Be\u{1B}Pq\u{1B}\u{1B}x\u{1B}\\f"))
        #expect(styled.plain == "ared\nbclink\ndef")
        #expect(styled.runs.reduce(0) { $0 + $1.length } == styled.plain.utf16.count)
        #expect(styled.runs.map(\.style) == [TextStyle(), TextStyle(foreground: .indexed(1)), TextStyle()])
    }

    @Test func aColorOpenedInOneReadColorsTheNext() {
        let first = StyledText.parse("ok \u{1B}[1;38;5;196mfail\n\u{1B}[")
        let second = StyledText.parse("more\n", from: first.endStyle)

        #expect(first.incomplete)
        #expect(first.plain == "ok fail\n")
        #expect(first.endStyle == TextStyle(foreground: .indexed(196), bold: true))
        #expect(second.runs == [TextStyleRun(length: 5, style: first.endStyle)])
    }

    // a CR ahead of a combining mark stayed in the text, so a followed log cut its dropped lines at the wrong place
    @Test func aLineBreakBeforeACombiningMarkCounts() {
        #expect(StyledText.parse("a\r\u{301}b\r\n\u{301}c").plain.unicodeScalars.elementsEqual("a\n\u{301}b\n\u{301}c".unicodeScalars))
    }
}
