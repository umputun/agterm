import WebKit
import XCTest
@testable import agterm
import agtermCore

final class HtmlOverlayFileDropTests: HtmlPageTestCase {
    @MainActor
    private final class HeldDispatch {
        var pending: [CheckedContinuation<ControlResponse, Never>] = []

        func release() {
            pending.forEach { $0.resume(returning: ControlResponse(ok: true)) }
            pending = []
        }
    }

    func testAnEvaluatedScriptRunsWithUserActivation() async throws {
        try write("probe.html", "<title>P</title>")
        let page = registry.page(for: try open("probe.html"), store: store)
        try await waitFor("loaded") { page.webView.title == "P" }
        _ = try await page.webView.evaluateJavaScript("document.title = 'act:' + navigator.userActivation.isActive")
        try await waitFor("probe ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:true")
    }

    func testAReplyAnsweredAtOnceResolvesWithoutUserActivation() async throws {
        registry.dispatch = { _ in ControlResponse(ok: true) }
        try write("now.html", Self.activationProbe)
        let page = registry.page(for: try open("now.html"), store: store)
        try await waitFor("continuation ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:false")
    }

    func testAReplyAnsweredLaterResolvesWithoutUserActivation() async throws {
        let held = holdDispatch()
        defer { held.release() }
        try write("later.html", Self.activationProbe)
        let page = registry.page(for: try open("later.html"), store: store)
        try await waitFor("request held") { held.pending.count == 1 }
        XCTAssertEqual(page.webView.title, "W")
        held.release()
        try await waitFor("continuation ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:false")
    }

    func testAReplyAfterALinkNavigationLeavesTheNewDocumentUntouched() async throws {
        let held = holdDispatch()
        defer { held.release() }
        try write("b.html", "<title>B</title>")
        try write("a.html", """
            <title>A</title><a id="go" href="b.html">b</a><script>
            agterm.request('version').then(() => { document.title = 'late' }, () => { document.title = 'late' });
            </script>
            """)
        let page = registry.page(for: try open("a.html"), store: store)
        try await waitFor("request held") { held.pending.count == 1 }
        _ = try await page.webView.evaluateJavaScript("document.getElementById('go').click()")
        try await waitFor("navigated") { page.webView.title == "B" }
        held.release()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(page.webView.title, "B")
    }

    private static let activationProbe = """
        <title>W</title><script>
        agterm.request('version').then(() => { document.title = 'act:' + navigator.userActivation.isActive });
        </script>
        """

    private func holdDispatch() -> HeldDispatch {
        let held = HeldDispatch()
        registry.dispatch = { _ in
            await withCheckedContinuation { held.pending.append($0) }
        }
        return held
    }

    private func write(_ name: String, _ html: String) throws {
        try html.write(to: pages.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func open(_ file: String) throws -> HtmlOverlay {
        let overlay = HtmlOverlay(source: .file(path: pages.appendingPathComponent(file).path, grantRoot: pages.path),
                                  javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }
}
