import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct MiscCommandsTests {
    private func keymapFile(_ text: String) throws -> URL { try keymapFile(Data(text.utf8)) }

    private func keymapFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("keymap-check-\(UUID().uuidString).conf")
        try data.write(to: url)
        return url
    }

    @Test func surfaceCursorAndSessionTypeTakeAPaneID() throws {
        let cursor = try Surface.Cursor.parse(["--target", "s1", "--pane-id", "tok"]).makeRequest()
        #expect(cursor == ControlRequest(cmd: .surfaceCursor, target: "s1", args: ControlArgs(paneID: "tok")))
        let typed = try agtermctlKit.Session.TypeText.parse(["hi", "--target", "s1", "--pane-id", "tok"]).makeRequest()
        #expect(typed == ControlRequest(cmd: .sessionType, target: "s1",
                                        args: ControlArgs(text: "hi", select: false, paneID: "tok")))
    }

    // an app predating the pane must refuse a pinned run rather than run it in the focused pane
    @Test func aPinnedCustomCommandRunUsesItsOwnWireCommand() throws {
        let plain = try Keymap.Run.parse(["Deploy", "--target", "s1"]).makeRequest()
        #expect(plain == ControlRequest(cmd: .keymapRun, target: "s1", args: ControlArgs(name: "Deploy")))
        let pinned = try Keymap.Run.parse(["Deploy", "--target", "s1", "--pane-id", "tok"]).makeRequest()
        #expect(pinned == ControlRequest(cmd: .keymapRunPane, target: "s1", args: ControlArgs(name: "Deploy", paneID: "tok")))
    }
}
