import SwiftUI
import XCTest
@testable import agterm
import agtermCore

private struct ShownPage: View {
    let store: AppStore
    let session: Session
    var isActive = false

    var body: some View {
        if let page = session.htmlOverlay {
            HtmlOverlayView(store: store, session: session, overlay: page, backgroundColor: nil, isActive: isActive,
                            visible: true, toolTipsShown: true, hideShown: false, foreground: .white, background: .black)
        }
    }
}

@MainActor
final class HtmlOverlayViewTests: HtmlPageTestCase {
    func testARestoredPageWhoseFileIsMissingOffersAReloadThatLoadsItOnceTheFileAppears() async throws {
        let file = pages.appendingPathComponent("later.html")
        for (navigation, chromeless) in [(false, false), (true, false), (false, true)] {
            let shape = "navigation \(navigation), chromeless \(chromeless)"
            let overlay = HtmlOverlay(source: .file(path: file.path, grantRoot: nil), navigation: navigation, chromeless: chromeless)
            let saved = try store.addPageSession(after: session.id, overlay: overlay).get()
            let restored = AppStore(persistence: PersistenceStore(directory: directory.appendingPathComponent("restored-\(UUID())")))
            restored.restore(from: store.snapshot())
            store.closeSession(saved.id)
            let row = try XCTUnwrap(restored.session(withID: saved.id))
            let view = NSHostingView(rootView: ShownPage(store: restored, session: row))
            let window = try host(view)
            defer {
                window.orderOut(nil)
                restored.closeSession(row.id)
                try? FileManager.default.removeItem(at: file)
            }

            try await waitFor("the missing file failed") { row.htmlOverlay?.loadState == .failed }
            window.orderFront(nil)
            let reloads = toolTips("Reload", in: view)
            XCTAssertEqual(reloads.count, navigation ? 2 : 1, shape)
            let reload = try XCTUnwrap(reloads.min { $0.convert($0.bounds, to: nil).midY < $1.convert($1.bounds, to: nil).midY }, shape)
            try "<!doctype html><html><head><title>later</title></head><body>later</body></html>"
                .write(to: file, atomically: true, encoding: .utf8)
            try click(reload, in: window)

            try await waitFor("the reload loaded the file") { row.htmlOverlay?.loadState == .loaded }
            try await waitFor("the reload's title, \(shape)") { row.htmlOverlay?.current?.title == "later" }
        }
    }

    func testAFailedPageLeavesMenuChordsToTheMenuUntilAReloadLoadsIt() async throws {
        let file = pages.appendingPathComponent("gone.html")
        let overlay = HtmlOverlay(source: .file(path: file.path, grantRoot: nil))
        let row = try store.addPageSession(after: session.id, overlay: overlay).get()
        let view = NSHostingView(rootView: ShownPage(store: store, session: row, isActive: true))
        let window = try host(view)
        defer {
            window.orderOut(nil)
            store.closeSession(row.id)
        }
        window.makeKeyAndOrderFront(nil)
        try await waitFor("the missing file failed") { row.htmlOverlay?.loadState == .failed }
        let page = try XCTUnwrap(registry.existing(overlay.id))
        let chord = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "k", charactersIgnoringModifiers: "k",
            isARepeat: false, keyCode: 40))

        XCTAssertTrue(registry.focusCover(of: row))
        XCTAssertFalse(page.webView.holdsFocus)
        XCTAssertFalse(window.performKeyEquivalent(with: chord))

        try "<!doctype html><html><body>back</body></html>".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(registry.reload(overlay.id, target: .current, store: store))
        try await waitFor("the reload took the keyboard") { row.htmlOverlay?.loadState == .loaded && page.webView.holdsFocus }

        page.webViewWebContentProcessDidTerminate(page.webView)
        try await waitFor("a page failing under focus gave it up") { !page.webView.holdsFocus }
    }

    private func toolTips(_ text: String, in root: NSView) -> [NSView] {
        (root.toolTip == text ? [root] : []) + root.subviews.flatMap { toolTips(text, in: $0) }
    }

    private func click(_ target: NSView, in window: NSWindow) throws {
        let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                              clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
    }
}
