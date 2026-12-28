import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct CommandsTests {
    /// Parse argv into a subcommand and build its `ControlRequest`. Throws if parsing or request-building fails.
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    @Test func actAcceptsAllBuiltInsIncludingPaletteOnlyActions() throws {
        for action in Action.allCases {
            #expect(try request(["act", action.rawValue]) == ControlRequest(cmd: .actionRun, args: ControlArgs(name: action.rawValue)))
        }
        #expect(throws: (any Error).self) { try request(["act", "session.page"]) }
    }

    @Test func callUsesWireNamesAndOnlyExplicitTargets() throws {
        for cmd in Command.allCases where cmd != .debugAppearance {
            #expect(try request(["call", cmd.rawValue]) == ControlRequest(cmd: cmd))
        }
        let page = #"{"html":"/tmp/test.html","javascript":true,"follow":true}"#
        #expect(try request(["call", "session.page", "--args", page]) ==
            ControlRequest(cmd: .sessionPage, args: ControlArgs(follow: true, html: "/tmp/test.html", javascript: true)))
        #expect(try request(["call", "keymap.run", "--target", "abc", "--args", #"{"name":"my command"}"#]) ==
            ControlRequest(cmd: .keymapRun, target: "abc", args: ControlArgs(name: "my command")))
    }

    @Test func callRejectsMisplacedWindowAddresses() throws {
        for cmd in ["window.delete", "window.rename", "window.remote.dismiss", "window.remote.reconnect"] {
            for json in [#"{"window":"W2"}"#, #"{"targets":["W2"]}"#] {
                let argv = ["call", cmd, "--args", json]
                #expect(throws: ValidationError.self) { try request(argv) }
                #expect(throws: ValidationError.self) { try request(argv + ["--target", "W1"]) }
            }
        }
        #expect(try request(["call", "window.delete", "--target", "W2"]) == ControlRequest(cmd: .windowDelete, target: "W2"))
        #expect(try request(["call", "session.close", "--target", "S2", "--args", #"{"window":"W1"}"#]) ==
            ControlRequest(cmd: .sessionClose, target: "S2", args: ControlArgs(window: "W1")))
    }

    @Test func callChecksArgumentsBeforeDestructiveCommandsAndPaste() throws {
        let fields = ["targets": #"["S1"]"#, "workspace": #""B""#, "workspaceName": #""work""#,
                      "pane": #""right""#, "paneID": #""P1""#, "sessions": #"["S1"]"#, "expectCompanions": "[]",
                      "name": #""unused""#, "text": #""hello""#, "window": #""W1""#, "undoable": "false",
                      "force": "true", "command": #""ls""#, "attachPending": "true"]
        let commands: [String: Set<String>] = [
            "workspace.delete": [], "session.split.close": [],
            "session.close": ["targets", "undoable"], "session.terminate": ["targets", "undoable"],
            "session.restart": ["pane", "paneID", "command", "attachPending"],
            "session.overlay.close": ["pane"], "zmx.kill": ["pane", "force"], "session.paste": ["pane"],
        ]
        for (command, allowed) in commands {
            for (key, value) in fields {
                let json = "{\"\(key)\":\(value)}"
                let call = try Call.parse([command, "--args", json])
                if key == "window" || allowed.contains(key) {
                    let expected = try JSONDecoder().decode(ControlArgs.self, from: Data(json.utf8))
                    #expect(try call.makeRequest().args == expected, "\(command) \(key)")
                } else {
                    #expect(throws: ValidationError.self, "\(command) \(key)") { try call.makeRequest() }
                }
            }
        }
    }

    @Test func callExplainsMisplacedArgumentsEvenWithATarget() throws {
        for (command, json, hint) in [
            ("workspace.delete", #"{"workspace":"B"}"#, "--target"),
            ("session.split.close", #"{"paneID":"P1"}"#, "session.split.close.pane"),
            ("session.close", #"{"expectCompanions":[]}"#, "session.close.checked"),
            ("zmx.kill", #"{"pane":"right","force":true,"paneID":"P1"}"#, "zmx.kill.pane"),
            ("session.paste", #"{"text":"hello"}"#, "session.paste.text"),
            ("session.paste", #"{"paneID":"P1"}"#, "Use pane"),
            ("session.paste", #"{"paneID":null}"#, "Use pane"),
            ("session.close", #"{"targets":["S2"]}"#, "either --target"),
            ("session.close", #"{"targets":["S1","S2"]}"#, "either --target"),
            ("session.terminate", #"{"targets":["S2"]}"#, "either --target"),
        ] {
            let call = try Call.parse([command, "--target", "S1", "--args", json])
            do {
                _ = try call.makeRequest()
                Issue.record("\(command) accepted \(json)")
            } catch let error as ValidationError {
                #expect(error.message.contains(hint))
            }
        }
    }

    @Test func callPreservesCatalogArgumentsOnlyForOperations() throws {
        let receipt = #"{"opID":"op","epoch":"e"}"#
        let checked = #"{"opID":"op","epoch":"e","panes":["P1"],"scratch":"none"}"#
        for cmd in ["workspace.delete", "session.split.close", "session.close", "session.terminate", "session.restart", "zmx.kill"] {
            let json = cmd == "workspace.delete" ? receipt : checked
            let call = try Call.parse([cmd, "--target", "id", "--args", json])
            let expected = try JSONDecoder().decode(ControlArgs.self, from: Data(json.utf8))
            #expect(try call.makeRequest().args == expected)
        }
        for (cmd, json) in [("session.paste", receipt), ("session.overlay.close", receipt), ("workspace.delete", checked),
                            ("session.close", #"{"panes":["P1"]}"#), ("session.close", #"{"opID":"op","epoch":"e","targets":["S1"],"panes":[]}"#)] {
            #expect(throws: ValidationError.self) { try Call.parse([cmd, "--args", json]).makeRequest() }
        }
    }

    @Test func callRejectsInvalidInputBeforeConnecting() {
        for json in ["[1]", "{", #"{"mode":1}"#, #"{"mdoe":"on"}"#] {
            #expect(throws: (any Error).self) { try request(["call", "session.split", "--args", json]) }
        }
        #expect(throws: (any Error).self) { try request(["call", "unknown"]) }
        #expect(throws: ValidationError.self) { try request(["call", "debug.appearance"]) }
    }

    @Test func sessionTypeWithPane() throws {
        let expected = ControlRequest(cmd: .sessionType, target: "s1",
                                      args: ControlArgs(text: "ls\n", select: false, pane: "right"))
        #expect(try request(["session", "type", "ls\n", "--pane", "right", "--target", "s1"]) == expected)
    }

    @Test func sessionStatusWithPaneID() throws {
        let expected = ControlRequest(cmd: .sessionStatus, target: "s1",
                                      args: ControlArgs(pane: "right", paneID: "agent-tok", status: "blocked"))
        #expect(try request(["session", "status", "blocked", "--pane", "right",
                             "--pane-id", "agent-tok", "--target", "s1"]) == expected)
    }

    @Test func sessionOverlayBlockPollCarriesPane() throws {
        let parsed = try Agtermctl.parseAsRoot(["session", "overlay", "open", "revdiff", "--block", "--pane", "right"])
        let open = try #require(parsed as? agtermctlKit.Session.Overlay.Open)
        #expect(open.resultRequest(id: "9f3c")
            == ControlRequest(cmd: .sessionOverlayResult, target: "9f3c", args: ControlArgs(pane: "right")))
    }

    // MARK: - socket-path precedence

    @Test func socketPathExplicitFlagWins() throws {
        let command = try Tree.parse(["--socket", "/tmp/explicit.sock"])
        let env = ["AGTERM_STATE_DIR": "/tmp/state", "HOME": "/Users/x"]
        #expect(command.options.socketPath(env: env) == "/tmp/explicit.sock")
    }

    @Test func socketPathStateDirOverHome() throws {
        let command = try Tree.parse([])
        let env = ["AGTERM_STATE_DIR": "/tmp/state", "HOME": "/Users/x"]
        #expect(command.options.socketPath(env: env) == "/tmp/state/agterm.sock")
    }

    #if os(Linux)
    @Test func socketPathFallsBackToHome() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/home/x"]
        #expect(command.options.socketPath(env: env) == "/home/x/.local/state/agterm/agterm.sock")
    }

    #else
    @Test func socketPathFallsBackToHome() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/Users/x"]
        #expect(command.options.socketPath(env: env) == "/Users/x/Library/Application Support/agterm/agterm.sock")
    }

    #endif
}
