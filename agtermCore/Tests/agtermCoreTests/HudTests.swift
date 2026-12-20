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
        let spec = HudSpec(message: "/help /compact </b> /tmp/report ~/notes /index.md")
        let rows = HudLayout.nativeRows(for: spec, columns: 80, rows: 8)
        #expect(rows.joined().compactMap(\.link) == ["/tmp/report", "~/notes", "/index.md"])
    }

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
