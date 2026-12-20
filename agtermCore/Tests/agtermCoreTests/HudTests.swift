import Foundation
import Testing
@testable import agtermCore

struct HudTests {
    // 1e12 seconds is finite and positive and still traps the scheduler's nanosecond conversion, so finite
    // and nonnegative is not the same question as schedulable.
    @Test(arguments: [-0.5, Double.nan, Double.infinity, -Double.infinity, 1e12, HudSpec.maxHideAfter + 0.5])
    func unschedulableDurationsAreRejected(_ seconds: Double) {
        #expect(!HudSpec.isValidHideAfter(seconds))
    }

    @Test func omittedMarkdownAndFontSizeDecodeToPlainAndInherited() throws {
        let spec = try JSONDecoder().decode(HudSpec.self, from: Data(#"{"message":"working"}"#.utf8))

        #expect(spec.markdown == false)
        #expect(spec.fontSize == nil)
    }

    @Test func omittedStickyAndFrameDecodeToAFramedPanelWithItsMargin() throws {
        let spec = try JSONDecoder().decode(HudSpec.self, from: Data(#"{"message":"working"}"#.utf8))

        #expect(!spec.sticky)
        #expect(spec.frame)
    }

    @Test func nativePlainTextKeepsLinkTargetsAcrossWrapsAndDimsDetails() {
        let url = "https://example.com/a-long-path"
        let spec = HudSpec(message: "See \(url)", detail: "done")
        let rows = HudLayout.nativeRows(for: spec, columns: 12, rows: 12)
        let linked = rows.joined().filter { $0.link != nil }
        #expect(linked.count > 1)
        #expect(linked.allSatisfy { $0.link == url })
        #expect(linked.map(\.text).joined() == url)
        #expect(rows.last?.first?.style == .dim)
        #expect(rows.last?.first?.text == "done")
    }

    @Test func slashCommandsStayPlainAlongsideFileLinks() {
        let message = "/help /compact </b> /tmp/report ~/notes /index.md. Try /help. Type /init for src/main.swift "
            + "/Users/me/My Dir/a.txt"
        let rows = HudLayout.nativeRows(for: HudSpec(message: message), columns: 200, rows: 8)
        #expect(rows.joined().compactMap(\.link) == ["/tmp/report", "~/notes", "/index.md.", "/Users/me/My Dir/a.txt"])
    }

    // a link cut by the panel opened its hidden tail
    @Test func aLinkCutByThePanelOpensOnlyWhatItShows() {
        let url = "https://accounts.example.com@evil.example/landing"
        func line(_ text: String, link: String? = nil, _ kind: HudMarkdown.Line.Kind = .text) -> HudMarkdown.Line {
            HudMarkdown.Line(lead: "", hang: "", runs: [HudMarkdown.Run(text: text, style: [], link: link)], kind: kind)
        }
        let label = HudMarkdown.Line(lead: "", hang: "", runs: [HudMarkdown.Run(text: "read ", style: [], link: url),
                                                                HudMarkdown.Run(text: "the report", style: .bold, link: url)],
                                     kind: .table)
        let spaced = HudMarkdown.Line(lead: "", hang: "", runs: [HudMarkdown.Run(text: "go further", style: []),
                                                                 HudMarkdown.Run(text: " on", style: [], link: url)],
                                      kind: .text)
        let lines = [line(url, .table), label, line("details ", link: url), spaced, line("/tmp/My File.txt"),
                     line("https://example.com/a"), line("https://example.com/a"), line(url)]
        let rows = HudMarkdown.fitted(HudMarkdown.rows(lines, width: 10), columns: 10, rows: 12)
        let linked = rows.joined().filter { $0.link != nil }
        func shown(_ link: String) -> String { linked.filter { $0.link == link }.map(\.text).joined() }
        #expect(Set(linked.compactMap(\.link)) == [url, "/tmp/My File.txt", "https://example.com/a"])
        #expect(shown(url) == "detailson")
        #expect(shown("/tmp/My File.txt") == "/tmp/MyFile.txt")
        #expect(shown("https://example.com/a") == "https://example.com/a")
    }

    #if canImport(Darwin)
    @Test func aMarkdownAutolinkCutByThePanelOpensNothing() {
        let message = "| www.accounts.example.com.evil.example/landing |\n|---|"
        let rows = HudLayout.nativeRows(for: HudSpec(message: message, markdown: true), columns: 16, rows: 12)
        #expect(rows.joined().map(\.text).joined().contains("www.acc"))
        #expect(rows.joined().allSatisfy { $0.link == nil })
    }
    #endif

    @Test(arguments: [
        "https://en.wikipedia.org/wiki/Swift_(programming_language)",
        "http://[::1]", "https://example.com/a[b]", "file:/tmp/report.md",
        "/Applications/Visual Studio Code.app", "/tmp/file.?!;"
    ])
    func detectedLinksKeepTheirCompleteDestination(_ raw: String) {
        let spec = HudSpec(message: "See (\(raw))")
        let rows = HudLayout.nativeRows(for: spec, columns: 20, rows: 20)
        let linked = rows.joined().filter { $0.link != nil }
        #expect(linked.map(\.text).joined() == raw)
        #expect(linked.allSatisfy { $0.link == raw })
    }

    @Test func diagnosticsAndURLDelimitersStayOutsideTheLink() {
        let spec = HudSpec(message: "/p/Main.swift:12:3: error https://example.org|more")
        let rows = HudLayout.nativeRows(for: spec, columns: 80, rows: 8)
        #expect(rows.joined().compactMap(\.link) == ["/p/Main.swift:12:3", "https://example.org"])
    }

    @Test func wideTableKeepsItsLastCellWhenThePaneHasRoom() {
        let value = String(repeating: "w", count: HudLayout.maxColumns)
        let spec = HudSpec(message: "| name | result |\n|---|---|\n| \(value) | passed |", spinner: .bar, markdown: true)
        let pane = PaneMetrics(cellWidth: 9, cellHeight: 18, paneWidth: 1400, paneHeight: 800)
        let layout = HudLayout.nativeLayout(for: spec, pane: pane)
        #expect(layout.rows.joined().map(\.text).joined().contains("passed"))
    }
}
