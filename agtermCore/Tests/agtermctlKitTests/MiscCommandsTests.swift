import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct MiscCommandsTests {
    @Test func keymapRunSendsTheNameWithItsTargetAndWindow() throws {
        let plain = try Keymap.Run.parse(["lazy git"]).makeRequest()
        #expect(plain.cmd == .keymapRun)
        #expect(plain.args?.name == "lazy git")

        let targeted = try Keymap.Run.parse(["Zed", "--target", "s1", "--window", "w1"]).makeRequest()
        #expect(targeted.target == "s1")
        #expect(targeted.args?.window == "w1")
        #expect(throws: (any Error).self) { try Keymap.Run.parse([]) }
    }

    @Test func keymapCheckIsNotAControlCommandAndNeedsAFile() throws {
        #expect(!(try Agtermctl.parseAsRoot(["keymap", "check", "/tmp/keymap.conf"]) is any RequestCommand))
        #expect(throws: (any Error).self) { try Keymap.Check.parse([]) }
        #expect(throws: (any Error).self) { try Keymap.Check.parse(["a.conf", "--socket", "/tmp/s"]) }
    }

    @Test func keymapCheckReportsOkForACleanFile() throws {
        let file = try keymapFile("map cmd+shift+e toggle_sidebar\ncommand \"lazy git\" ctrl+a>g lazygit\n")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(Keymap.Check.report(parseKeymap(try String(contentsOf: file, encoding: .utf8)).diagnostics) == ("ok", true))
        try Keymap.Check.parse([file.path]).run()
    }

    @Test func keymapCheckPrintsEachDiagnosticAndFails() throws {
        let report = Keymap.Check.report([KeymapDiagnostic(line: 3, message: "unknown verb 'mapp'"),
                                          KeymapDiagnostic(line: 0, message: "two actions share cmd+d")])
        #expect(report == ("line 3: unknown verb 'mapp'\ntwo actions share cmd+d", false))

        let file = try keymapFile("map cmd+shift+e toggle_sidebar\nmapp cmd+k clear\n")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: ExitCode(1)) { try Keymap.Check.parse([file.path]).run() }
    }

    @Test func keymapCheckRefusesAMissingOrNonUTF8File() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).conf")
        #expect(throws: SocketClientError.self) { try Keymap.Check.parse([missing.path]).run() }

        let binary = try keymapFile(Data([0x6d, 0x61, 0x70, 0xff, 0xfe]))
        defer { try? FileManager.default.removeItem(at: binary) }
        #expect(throws: SocketClientError.self) { try Keymap.Check.parse([binary.path]).run() }
    }

    private func keymapFile(_ text: String) throws -> URL { try keymapFile(Data(text.utf8)) }

    private func keymapFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("keymap-check-\(UUID().uuidString).conf")
        try data.write(to: url)
        return url
    }

    @Test func browserLinksSendsItsModeOrNoneAndTakesNoWindow() throws {
        #expect(try Browser.Links.parse([]).makeRequest() == ControlRequest(cmd: .browserLinks))
        for mode in ["browser", "overlay", "overlay95", "overlay75", "overlay50"] {
            #expect(try Browser.Links.parse([mode]).makeRequest()
                == ControlRequest(cmd: .browserLinks, args: ControlArgs(mode: mode)))
        }
        #expect(throws: (any Error).self) { try Browser.Links.parse(["tab"]) }
        #expect(throws: (any Error).self) { try Browser.Links.parse(["overlay60"]) }
        #expect(throws: (any Error).self) { try Browser.Links.parse(["overlay", "--window", "w1"]) }
    }

    @Test func updateCheckSendsTheCommandAndTakesNoWindow() throws {
        #expect(try Update.Check.parse([]).makeRequest() == ControlRequest(cmd: .updateCheck))
        #expect(throws: (any Error).self) { try Update.Check.parse(["--window", "w1"]) }
    }

    @Test func surfaceCursorAndSessionTypeTakeAPaneID() throws {
        let cursor = try Surface.Cursor.parse(["--target", "s1", "--pane-id", "tok"]).makeRequest()
        #expect(cursor == ControlRequest(cmd: .surfaceCursor, target: "s1", args: ControlArgs(paneID: "tok")))
        let typed = try agtermctlKit.Session.TypeText.parse(["hi", "--target", "s1", "--pane-id", "tok"]).makeRequest()
        #expect(typed == ControlRequest(cmd: .sessionType, target: "s1",
                                        args: ControlArgs(text: "hi", select: false, paneID: "tok")))
    }

    @Test func aPickTimeoutIsSentAndAnInvalidOneRefused() throws {
        let command = try Pick.Open.parse(["--timeout", "10"])

        #expect(try command.makeRequest(input: Data("a\n".utf8)).args?.timeout == 10)
        #expect(throws: (any Error).self) { try Pick.Open.parse(["--timeout", "-1"]) }
    }
}
