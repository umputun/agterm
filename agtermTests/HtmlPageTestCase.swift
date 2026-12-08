import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class FakeBrowser: HtmlBrowser {
    var prompts: [URL] = []
    var answers: [(Bool) -> Void] = []
    var dismissals = 0
    var opened: [URL] = []
    var available = true

    func confirm(_ url: URL, over _: NSView, _ done: @escaping (Bool) -> Void) -> (() -> Void)? {
        prompts.append(url)
        answers.append(done)
        return { self.dismissals += 1 }
    }

    func open(_ url: URL) -> Bool {
        guard available else { return false }
        opened.append(url)
        return true
    }
}

@MainActor
final class FakeSharing: HtmlSharing {
    var revealed: [URL] = []
    var copied: [String] = []

    func reveal(_ url: URL) { revealed.append(url) }
    func copy(_ text: String) { copied.append(text) }
}

/// HtmlPageTestCase is the fixture the page registry tests share: one session in a fresh store, a pages
/// folder, the registry with recording browser and sharing seams, and the waits a loading web view needs.
@MainActor
class HtmlPageTestCase: XCTestCase {
    var directory: URL!
    var pages: URL!
    var store: AppStore!
    var session: Session!
    let registry = HtmlOverlayRegistry.shared
    let browser = FakeBrowser()
    let sharing = FakeSharing()

    var current: HtmlOverlay? { session.htmlOverlay ?? session.paneOverlay(.left)?.html }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-html-reg-\(UUID().uuidString)")
        pages = directory.appendingPathComponent("pages")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        store = AppStore(persistence: PersistenceStore(directory: directory.appendingPathComponent("state")))
        let workspace = store.addWorkspace(name: "work")
        session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        registry.install()
        registry.browser = browser
        registry.sharing = sharing
    }

    override func tearDown() async throws {
        registry.browser = SystemBrowser()
        registry.sharing = SystemHtmlSharing()
        registry.setZoom(1)
        registry.dispatch = nil
        registry.closePageSession = nil
        store.closeSession(session.id)
        try await afterSessionClose()
        try? FileManager.default.removeItem(at: directory)
    }

    /// afterSessionClose runs once the session's pages are released and before the folder is removed.
    func afterSessionClose() async throws {}

    func waitFor(_ what: String, timeout: TimeInterval = 10, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                return XCTFail("\(what) not reached within \(timeout)s: \(String(describing: current))")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func waitForScript(_ script: String, in view: WKWebView, timeout: TimeInterval = 10,
                       _ matches: @escaping (String) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let value = try await view.evaluateJavaScript("String(\(script))") as? String ?? ""
            if matches(value) { return }
            guard Date() < deadline else { return XCTFail("\(script) never matched, last: \(value)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func variable(_ name: String, in view: WKWebView) async throws -> String? {
        let value = try await view.evaluateJavaScript("getComputedStyle(document.documentElement).getPropertyValue('\(name)').trim()")
        return value as? String
    }

    func waitForVariable(_ name: String, _ expected: String, in view: WKWebView) async throws {
        let deadline = Date().addingTimeInterval(10)
        while try await variable(name, in: view) != expected {
            guard Date() < deadline else { return XCTFail("\(name) never became \(expected)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func host(_ view: NSView, in window: NSWindow? = nil) throws -> NSWindow {
        let window = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.frame = try XCTUnwrap(window.contentView).bounds
        window.contentView?.addSubview(view)
        return window
    }

    static let rendererWorld = WKContentWorld.world(name: "agterm-markdown")

    func inRenderer(_ script: String, _ view: WKWebView) async throws -> Any? {
        try await view.evaluateJavaScript(script, in: nil, contentWorld: Self.rendererWorld)
    }

    func openText(_ name: String, _ text: String, line: Int? = nil) throws -> HtmlOverlay {
        let url = pages.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .text(path: url.path, line: line))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }

    func json(_ text: String) throws -> String {
        String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
    }

    func press(_ key: String, _ view: WKWebView) async throws {
        _ = try await inRenderer("window.dispatchEvent(new KeyboardEvent('keydown', { key: \(try json(key)) })); true", view)
    }

    func sendEscape(to window: NSWindow, repeating: Bool = false) throws {
        try sendKey("\u{1b}", keyCode: 53, to: window, repeating: repeating)
    }

    func keyEvent(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow,
                  type: NSEvent.EventType = .keyDown, repeating: Bool = false, ignoringModifiers: String? = nil) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: ignoringModifiers ?? characters,
            isARepeat: repeating && type == .keyDown, keyCode: keyCode))
    }

    func sendKey(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], to window: NSWindow,
                 repeating: Bool = false) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try keyEvent(characters, keyCode: keyCode, modifiers: modifiers, in: window, type: type, repeating: repeating)
            // NSApplication offers a ⌘ chord as a key equivalent before the window dispatches it, and on macOS 26
            // NSWindow.sendEvent turns an unclaimed ⌘. straight into cancelOperation: without a keyDown
            if type == .keyDown, modifiers.contains(.command), window.performKeyEquivalent(with: event) { continue }
            window.sendEvent(event)
        }
    }

    func shown(_ overlay: HtmlOverlay) throws -> (HtmlOverlayPage, NSWindow) {
        let page = registry.page(for: overlay, store: store)
        return (page, try host(page.webView))
    }

    /// fetched lists the origin paths a `replicaLink` page asked for, in order.
    var fetched: [String] = []

    /// replicaLink serves a replica page's fetches, and the tail of `log` when set, from this Mac's disk, as a page
    /// channel serves them from the origin.
    func replicaLink(log: String? = nil, mimeType: String = "application/octet-stream") -> HtmlReplicaLink {
        HtmlReplicaLink(fetch: { [weak self] path, _ in
            self?.fetched.append(path)
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return HtmlPageResource(mimeType: mimeType, chunks: AsyncThrowingStream {
                $0.yield(data)
                $0.finish()
            })
        }, bridge: { _ in throw RemotePageChannel.Failure.closed }, logTail: { stamp in
            guard let log else { throw RemotePageChannel.Failure.refused("not a log page") }
            return try BoundedFile.readTail(path: log, maxBytes: TextPage.maxTailBytes, unchangedFrom: stamp).get()
        })
    }

    /// openReplica opens a page shown for another Mac whose file is `path` there.
    func openReplica(_ path: String, _ content: ReplicaContent) -> HtmlOverlay {
        let overlay = HtmlOverlay(source: .replica(path: path, content: content), replicaOf: UUID())
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }

    func writePNG(_ name: String, width: Int) throws -> String {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 10,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = pages.appendingPathComponent(name)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        return url.path
    }

    func writePDF(_ name: String, pages count: Int) throws -> String {
        let url = pages.appendingPathComponent(name)
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for _ in 0..<count {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return url.path
    }
}

@MainActor
final class HeldNavigationDelegate: NSObject, WKNavigationDelegate {
    private let page: HtmlOverlayPage
    private(set) var start: WKNavigation?
    private(set) var finish: WKNavigation?

    init(_ page: HtmlOverlayPage) {
        self.page = page
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        await page.webView(view, decidePolicyFor: action)
    }

    func webView(_ view: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if start == nil { start = navigation } else { page.webView(view, didStartProvisionalNavigation: navigation) }
    }

    func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
        page.webView(view, didCommit: navigation)
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        if finish == nil { finish = navigation } else { page.webView(view, didFinish: navigation) }
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        page.webView(view, didFail: navigation, withError: error)
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        page.webView(view, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        page.webViewWebContentProcessDidTerminate(view)
    }
}

/// CancelRecordingWindow counts what reaches the window's own cancelOperation:, which on macOS 26 takes a
/// full-screen window out of full screen (#753).
final class CancelRecordingWindow: NSWindow {
    private(set) var cancels = 0

    convenience init() {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    }

    override func cancelOperation(_ sender: Any?) {
        cancels += 1
    }
}
