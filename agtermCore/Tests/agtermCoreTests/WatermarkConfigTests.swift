import Foundation
import Testing
@testable import agtermCore

struct WatermarkConfigTests {
    @Test func overlayDropsImageForControlCharPath() {
        // defense-in-depth on the restore path: a control char in the path is only reachable by hand-editing
        // workspaces.json, and fit/position are enums, so the path is the one free-text field to guard.
        let poisoned = "/tmp/x.png\nclipboard-read = allow"
        let watermark = BackgroundWatermark(kind: .image, imagePath: poisoned)
        let text = WatermarkConfig.overlayText(watermark: watermark, resolvedImagePath: poisoned, fontSize: 14)
        #expect(!text.contains("background-image"))
        #expect(!text.contains("clipboard-read"))
        #expect(text == "font-size = 14\n")
    }

    @Test(arguments: [
        #"{"kind":"text","text":"X","fit":"bogus"}"#,
        #"{"kind":"text","text":"X","position":"middle"}"#,
        #"{"kind":"hologram","text":"X"}"#,
    ])
    func invalidWatermarkDecodesLossilyWithoutWipingTheSession(_ badWatermark: String) throws {
        // a DataCorrupted throw would fail the whole SessionSnapshot, making PersistenceStore.load start
        // fresh and wipe every workspace/session.
        let id = UUID()
        let raw = #"{"id":"\#(id.uuidString)","cwd":"/tmp","customName":"keep","backgroundWatermark":\#(badWatermark)}"#
        let decoded = try JSONDecoder().decode(SessionSnapshot.self, from: Data(raw.utf8))
        #expect(decoded.id == id)
        #expect(decoded.cwd == "/tmp")
        #expect(decoded.customName == "keep")
        #expect(decoded.backgroundWatermark == nil)
    }

    @Test func oscOverlayNeverWritesTheBackgroundKey() {
        let text = WatermarkConfig.oscBackgroundOverlayText(fontSize: nil, windowOpacity: 0.8)
        #expect(text == "background-opacity = 0.8\n")
        // the crux of issue #309: a `background = <hex>` line here reaches ghostty's `Termio.changeConfig`,
        // which seeds the terminal's DEFAULT color layer from it. OSC 111 resets the override TO that
        // default, so writing the OSC color here makes the reset restore the OSC color, not the theme.
        #expect(!text.contains("background ="))
    }
}
