import WebKit
import XCTest
@testable import agterm

@MainActor
final class StagedPageSourceTests: XCTestCase {
    private let pageID = UUID()

    private func body(_ source: StagedPageSource, _ path: String) async throws -> (String, Data) {
        let resource = try await source.source(path)
        var data = Data()
        for try await chunk in resource.chunks { data.append(chunk) }
        return (resource.mimeType, data)
    }

    private func assertNothing(_ source: StagedPageSource, _ path: String, line: UInt = #line) async {
        do {
            _ = try await source.source(path)
            XCTFail("\(path) was served", line: line)
        } catch {}
    }

    func testAStagedPictureIsServedOnceFromItsLoadAddress() async throws {
        let source = StagedPageSource(pageID: pageID, segment: "image")
        let url = try XCTUnwrap(source.stage(Data([1, 2, 3]), mimeType: "image/png", load: 2))
        XCTAssertEqual(url.scheme, HtmlPageSchemeHandler.scheme)
        XCTAssertEqual(url.host, pageID.uuidString.lowercased())

        let (mime, data) = try await body(source, url.path)
        XCTAssertEqual(mime, "image/png")
        XCTAssertEqual(data, Data([1, 2, 3]))
        await assertNothing(source, url.path)
    }

    func testANewerLoadKeepsItsPictureWhenTheOlderAddressIsAsked() async throws {
        let source = StagedPageSource(pageID: pageID, segment: "image")
        let older = try XCTUnwrap(source.stage(Data([1]), mimeType: "image/png", load: 1))
        let newer = try XCTUnwrap(source.stage(Data([2]), mimeType: "image/gif", load: 2))

        await assertNothing(source, older.path)
        let (mime, data) = try await body(source, newer.path)
        XCTAssertEqual(mime, "image/gif")
        XCTAssertEqual(data, Data([2]))
    }

    func testClearDropsAPictureNobodyTook() async throws {
        let source = StagedPageSource(pageID: pageID, segment: "image")
        let url = try XCTUnwrap(source.stage(Data([1]), mimeType: "image/png", load: 1))
        source.clear()
        await assertNothing(source, url.path)
    }

    func testAPdfIsStagedUnderItsOwnSegment() async throws {
        let source = StagedPageSource(pageID: pageID, segment: "pdf")
        let url = try XCTUnwrap(source.stage(Data([7]), mimeType: "application/pdf", load: 3))
        XCTAssertEqual(url.path, "/pdf/3")

        await assertNothing(source, "/image/3")
        let (mime, data) = try await body(source, url.path)
        XCTAssertEqual(mime, "application/pdf")
        XCTAssertEqual(data, Data([7]))
    }

    // one-shot staging relies on this: a second request for the same load would find nothing
    func testWebKitsPdfViewRequestsTheStagedAddressOncePerLoad() async throws {
        var requests: [String] = []
        let data = Data("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj 2 0 obj<</Type/Pages/Kids[]/Count 0>>endobj\n%%EOF\n".utf8)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(HtmlPageSchemeHandler(pageID: pageID, source: { @MainActor path in
            requests.append(path)
            return HtmlPageResource(mimeType: "application/pdf", chunks: AsyncThrowingStream { $0.yield(data); $0.finish() })
        }), forURLScheme: HtmlPageSchemeHandler.scheme)
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.orderOut(nil) }

        view.load(URLRequest(url: try XCTUnwrap(HtmlPageSchemeHandler.url(pageID: pageID, path: "/pdf/1"))))
        let deadline = Date().addingTimeInterval(10)
        var type: String?
        while type != "application/pdf", Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            type = try? await view.evaluateJavaScript("document.embeds.length ? document.contentType : ''") as? String
        }

        XCTAssertEqual(type, "application/pdf")
        XCTAssertEqual(requests, ["/pdf/1"])
    }

    func testAnotherPathGetsNothing() async throws {
        let source = StagedPageSource(pageID: pageID, segment: "image")
        _ = source.stage(Data([1]), mimeType: "image/png", load: 1)
        await assertNothing(source, "/image/2")
        await assertNothing(source, "/style.css")
    }
}
