import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class HtmlOverlayRegistryStagedPagesTests: HtmlPageTestCase {
    // regression: reload --current reloaded the about:blank document instead of the picture
    func testAnImagePageShowsThePictureAndReloadsItFromTheFile() async throws {
        let path = try writePNG("shot.png", width: 30)
        let overlay = HtmlOverlay(source: .image(path: path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store)
        try await waitForScript("document.images[0] ? String(document.images[0].naturalWidth) : ''", in: page.webView) { $0 == "30" }
        try await waitForScript("document.images[0] ? document.images[0].src.split(':')[0] : ''", in: page.webView) { $0 == HtmlPageSchemeHandler.scheme }

        _ = try writePNG("shot.png", width: 40)
        XCTAssertNil(registry.reload(page.id, target: .current, store: store))

        try await waitForScript("document.images[0] ? String(document.images[0].naturalWidth) : ''", in: page.webView) { $0 == "40" }
    }

    func testAnImageReplicaShowsTheFetchedPictureUnthemedOnAClearCanvas() async throws {
        let path = try writePNG("shot.png", width: 30)
        let page = registry.page(for: openReplica(path, .image(width: 30, height: 10)), store: store, replica: replicaLink())

        try await waitForScript("document.images[0] ? String(document.images[0].naturalWidth) : ''", in: page.webView) { $0 == "30" }
        try await waitForScript("document.images[0] ? document.images[0].src.split(':')[0] : ''", in: page.webView) { $0 == HtmlPageSchemeHandler.scheme }
        XCTAssertEqual(page.webView.value(forKey: "drawsBackground") as? Bool, false)
        XCTAssertEqual(page.webView.configuration.userContentController.userScripts.count, 1, "the theme script alone")
        XCTAssertEqual(fetched, [path])

        _ = try writePNG("shot.png", width: 40)
        XCTAssertNil(registry.reload(page.id, target: .current, store: store))
        try await waitForScript("document.images[0] ? String(document.images[0].naturalWidth) : ''", in: page.webView) { $0 == "40" }
    }

    func testAnImageThatIsNoPictureFailsThePageLocallyAndAsAReplica() async throws {
        let path = pages.appendingPathComponent("fake.png").path
        try Data("not a picture".utf8).write(to: URL(fileURLWithPath: path))
        let overlay = HtmlOverlay(source: .image(path: path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        _ = registry.page(for: overlay, store: store)
        try await waitFor("local failed") { self.current?.loadState == .failed }
        XCTAssertEqual(current?.loadError, ImageFile.Failure.notAnImage(path).description)

        store.closeOverlay(session.id)
        _ = registry.page(for: openReplica(path, .image(width: 30, height: 10)), store: store, replica: replicaLink())
        try await waitFor("replica failed") { self.current?.loadState == .failed }
        XCTAssertEqual(current?.loadError, ImageFile.Failure.notAnImage(path).description)
    }

    // regression: the earlier load's late start and finish undid a reload whose read had failed
    func testAFailedReloadStaysFailedWhenTheEarlierLoadReportsLate() async throws {
        let path = try writePNG("late.png", width: 30)
        let overlay = HtmlOverlay(source: .image(path: path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store)
        let held = HeldNavigationDelegate(page)
        page.webView.navigationDelegate = held
        defer { page.webView.navigationDelegate = page }
        try await waitFor("finish held") { held.finish != nil }
        try Data("not a picture".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertNil(registry.reload(page.id, target: .current, store: store))
        try await waitFor("reload failed") { self.current?.loadState == .failed }

        page.webView(page.webView, didStartProvisionalNavigation: held.start)
        page.webView(page.webView, didFinish: held.finish)
        XCTAssertEqual(current?.loadState, .failed)
        XCTAssertEqual(current?.loadError, ImageFile.Failure.notAnImage(path).description)
    }

    func testAnImageReadFinishingAfterCloseIsDropped() async throws {
        let overlay = HtmlOverlay(source: .image(path: try writePNG("late.png", width: 30)))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store)

        page.close()
        try await Task.sleep(for: .milliseconds(500))

        XCTAssertNil(page.webView.url)
        store.closeOverlay(session.id)
    }

    private func openPdf(_ path: String) -> HtmlOverlay {
        let overlay = HtmlOverlay(source: .pdf(path: path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }

    private func checkPdfShown(_ page: HtmlOverlayPage, path: String, load: Int) async throws {
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        XCTAssertEqual(page.webView.url?.scheme, HtmlPageSchemeHandler.scheme)
        XCTAssertEqual(page.webView.url?.path, "/pdf/\(load)")
        let type = try await page.webView.evaluateJavaScript("document.contentType")
        XCTAssertEqual(type as? String, PdfPage.mimeType)
        XCTAssertEqual(current?.current?.page, path, "the page names its file, never the staged address")
        XCTAssertEqual(current?.identity, URL(fileURLWithPath: path).lastPathComponent)
    }

    func testAPdfPageShowsItsCheckedBytesWithNoBridgeScriptOrGrant() async throws {
        let path = try writePDF("spec.pdf", pages: 2)
        let page = registry.page(for: openPdf(path), store: store)

        try await checkPdfShown(page, path: path, load: 1)
        XCTAssertFalse(page.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        XCTAssertNotEqual(page.webView.value(forKey: "drawsBackground") as? Bool, false, "WebKit's pdf view paints its own canvas")
        let bridge = try await page.webView.evaluateJavaScript("typeof window.webkit?.messageHandlers?.agterm", in: nil,
                                                               contentWorld: HtmlOverlayBridge.world)
        XCTAssertEqual(bridge as? String, "undefined")
    }

    func testAPdfPageMarginFollowsTheTerminalThemeAndAnImagePageKeepsTheSystemAppearance() async throws {
        let palette = (0..<16).map { _ in "#808080" }
        let pdf = registry.page(for: openPdf(try writePDF("spec.pdf", pages: 1)), store: store)
        XCTAssertNotNil(pdf.webView.appearance)

        pdf.applyTheme(HtmlOverlayTheme(background: "#000000", foreground: "#ffffff", dark: true, palette: palette))
        XCTAssertEqual(pdf.webView.appearance?.name, .darkAqua)
        pdf.applyTheme(HtmlOverlayTheme(background: "#ffffff", foreground: "#000000", dark: false, palette: palette))
        XCTAssertEqual(pdf.webView.appearance?.name, .aqua)
        store.closeOverlay(session.id)

        let image = HtmlOverlay(source: .image(path: try writePNG("shot.png", width: 30)))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: image, sizePercent: nil))
        let picture = registry.page(for: image, store: store)
        picture.applyTheme(HtmlOverlayTheme(background: "#000000", foreground: "#ffffff", dark: true, palette: palette))
        XCTAssertNil(picture.webView.appearance)
    }

    func testAPdfReplicaShowsTheFetchedBytes() async throws {
        let path = try writePDF("spec.pdf", pages: 1)
        let page = registry.page(for: openReplica(path, .pdf), store: store, replica: replicaLink())

        try await checkPdfShown(page, path: path, load: 1)
        XCTAssertEqual(fetched, [path])
    }

    func testAFileThePdfCheckRefusesFailsThePageLocallyAndAsAReplica() async throws {
        let fake = pages.appendingPathComponent("fake.pdf").path
        try Data("<html><script>x</script>".utf8).write(to: URL(fileURLWithPath: fake))
        let big = try writePDF("big.pdf", pages: 1)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: big))
        try handle.truncate(atOffset: UInt64(PdfPage.maxBytes + 1))
        try handle.close()
        let fifo = pages.appendingPathComponent("pipe.pdf").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)

        for (path, failure) in [(fake, PdfPage.Failure.notPdf(fake)), (big, .tooLarge(big)), (fifo, .unreadable(fifo))] {
            _ = registry.page(for: openPdf(path), store: store)
            try await waitFor("\(path) failed") { self.current?.loadState == .failed }
            XCTAssertEqual(current?.loadError, failure.description)
            store.closeOverlay(session.id)
        }
        _ = registry.page(for: openReplica(fake, .pdf), store: store, replica: replicaLink())
        try await waitFor("replica failed") { self.current?.loadState == .failed }
        XCTAssertEqual(current?.loadError, PdfPage.Failure.notPdf(fake).description)
    }

    func testAPdfReloadReadsTheFileAgain() async throws {
        let path = try writePDF("spec.pdf", pages: 1)
        let page = registry.page(for: openPdf(path), store: store)
        try await checkPdfShown(page, path: path, load: 1)

        _ = try writePDF("spec.pdf", pages: 2)
        XCTAssertNil(registry.reload(page.id, target: .current, store: store))
        try await waitFor("second load") { page.webView.url?.path == "/pdf/2" && !page.webView.isLoading }
        try await checkPdfShown(page, path: path, load: 2)

        try FileManager.default.removeItem(atPath: path)
        XCTAssertNil(registry.reload(page.id, target: .current, store: store))
        try await waitFor("reload failed") { self.current?.loadState == .failed }
        XCTAssertEqual(current?.loadError, PdfPage.Failure.unreadable(path).description)
    }

    func testAFailedPdfReloadStaysFailedWhenTheEarlierLoadReportsLate() async throws {
        let path = try writePDF("late.pdf", pages: 1)
        let page = registry.page(for: openPdf(path), store: store)
        let held = HeldNavigationDelegate(page)
        page.webView.navigationDelegate = held
        defer { page.webView.navigationDelegate = page }
        try await waitFor("finish held") { held.finish != nil }
        try Data("not a pdf".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertNil(registry.reload(page.id, target: .current, store: store))
        try await waitFor("reload failed") { self.current?.loadState == .failed }

        page.webView(page.webView, didStartProvisionalNavigation: held.start)
        page.webView(page.webView, didFinish: held.finish)
        XCTAssertEqual(current?.loadState, .failed)
        XCTAssertEqual(current?.loadError, PdfPage.Failure.notPdf(path).description)
    }

    func testAPdfPageStaysInItsOverlay() async throws {
        let overlay = openPdf(try writePDF("spec.pdf", pages: 1))
        _ = registry.page(for: overlay, store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded }

        XCTAssertEqual(registry.navigate(overlay.id, .browser), OverlayHtmlError.pdfInOverlay)
        XCTAssertEqual(registry.navigate(overlay.id, .finder), OverlayHtmlError.finderRequiresFile)
        XCTAssertEqual(browser.opened, [])
        XCTAssertEqual(sharing.revealed, [])
    }
}
