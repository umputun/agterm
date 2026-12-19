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

    @Test func plainPanelHeightAccountsForWrappingAtTheRequestedWidth() {
        let spec = HudSpec(message: "1234567890 1234567890", spinner: .bar, sizePercent: 20)
        let pane = PaneMetrics(cellWidth: 10, cellHeight: 20, paneWidth: 1000, paneHeight: 600)
        let layout = HudLayout.nativeLayout(for: spec, pane: pane)
        #expect(layout.rows.count == 2)
        #expect(HudLayout.panelSize(for: spec, pane: pane).heightPoints == 80)
    }
}
