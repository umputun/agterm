import AppKit
import GhosttyKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class GhosttyCallbacksTests: XCTestCase {
    private var selection: NSPasteboard { GhosttyCallbacks.pasteboard(for: GHOSTTY_CLIPBOARD_SELECTION) }

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            preserve(.general)
            preserve(selection)
        }
    }

    func testSelectionWriteLandsOnPrivatePasteboardAndLeavesGeneralAlone() {
        seed(.general, "keep me")
        write("selected text", location: GHOSTTY_CLIPBOARD_SELECTION)
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "keep me")
        XCTAssertEqual(selection.string(forType: .string), "selected text")
    }

    func testAWriteFromARetiredSurfaceIsDropped() {
        let view = GhosttySurfaceView(workingDirectory: "/tmp")
        seed(selection, "old selection")
        write("from a live pane", location: GHOSTTY_CLIPBOARD_SELECTION, from: view)
        XCTAssertEqual(selection.string(forType: .string), "from a live pane")

        view.retired.withLock { $0 = true }
        write("from a closed pane", location: GHOSTTY_CLIPBOARD_SELECTION, from: view)

        XCTAssertEqual(selection.string(forType: .string), "from a live pane")
    }

    private func write(_ text: String, location: ghostty_clipboard_e, from view: GhosttySurfaceView? = nil) {
        let ud = view.map { Unmanaged.passUnretained($0).toOpaque() }
        "text/plain".withCString { mime in
            text.withCString { data in
                var item = ghostty_clipboard_content_s(mime: mime, data: data, len: text.utf8.count)
                GhosttyApp.shared.callbacks.writeClipboard(ud: ud, location: location, content: &item, len: 1, confirm: false)
            }
        }
    }

    private func seed(_ pasteboard: NSPasteboard, _ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func preserve(_ pasteboard: NSPasteboard) {
        let saved: [NSPasteboardItem] = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        addTeardownBlock {
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved) }
        }
    }
}
