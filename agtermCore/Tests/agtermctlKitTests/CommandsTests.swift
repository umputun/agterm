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
        for cmd in Command.allCases where cmd != .debugAppearance && cmd != .sessionOverlayCall {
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
        for cmd in ["window.delete", "window.close"] {
            for json in [#"{"name":"Build"}"#, #"{"window":null}"#] {
                #expect(throws: ValidationError.self) { try request(["call", cmd, "--args", json]) }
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
                      "force": "true", "command": #""ls""#, "attachPending": "true",
                      "page": #""P1""#, "value": #""yes""#, "current": "true"]
        let commands: [String: Set<String>] = [
            "workspace.delete": [], "session.split.close": [],
            "session.close": ["targets", "undoable"], "session.terminate": ["targets", "undoable"],
            "session.restart": ["pane", "paneID", "command", "attachPending"],
            "session.overlay.close": ["pane"], "zmx.kill": ["pane", "force"], "session.paste": ["pane"],
            "session.overlay.submit": ["pane", "value"], "session.overlay.reload": ["pane", "current"],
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
        for cmd in ["session.close", "session.terminate"] {
            let argv = ["call", cmd, "--target", "S1", "--args", #"{"targets":["S2"]}"#]
            #expect(throws: ValidationError.self) { try request(argv) }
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

    private static let page = "550e8400-e29b-41d4-a716-446655440000"

    @Test func callAddressesAPageMethod() throws {
        var args = ControlArgs()
        args.method = "comments.reply"
        args.params = .object(["id": .string("n3"), "window": .null])
        let json = #"{"id":"n3","window":null}"#
        let expected = ControlRequest(cmd: .sessionOverlayCall, target: Self.page, args: args)
        #expect(try request(["call", "\(Self.page):comments.reply", "--args", json]) == expected)
        #expect(try request(["call", "session.overlay.call", "--target", Self.page,
                             "--args", #"{"method":"comments.reply","params":\#(json)}"#]) == expected)
        #expect(try request(["call", "\(Self.page):comments.pending"]).args?.params == .object([:]))
        #expect(try request(["call", "\(Self.page):comments.pending", "--args", "null"]).args?.params == .object([:]))
        #expect(try request(["call", "session.overlay.call", "--target", Self.page,
                             "--args", #"{"method":"comments.pending","params":null}"#]).args?.params == .object([:]))
    }

    @Test func callRejectsMalformedPageCallsBeforeConnecting() {
        let page = Self.page
        for argv in [["550e8400:a.b"], ["active:a.b"], [":a.b"], ["\(page):"], ["\(page):a"], ["\(page):a."], ["\(page):.b"],
                     ["\(page):a.b.c"], ["\(page):a.b:c"], ["\(page):a. b"], ["session.split:a.b"], ["\(page):a.b", "--target", page],
                     ["\(page):a.b", "--args", "[1]"], ["\(page):a.b", "--args", "42"], ["\(page):a.b", "--args", "{"]] {
            #expect(throws: ValidationError.self, "\(argv)") { try Call.parse(argv).makeRequest() }
        }
        for json in [#"{"params":{}}"#, #"{"method":"a.b","params":false}"#, #"{"method":"a.b","window":null}"#, #"{"method":"a.b","opID":null}"#] {
            let argv = ["session.overlay.call", "--target", page, "--args", json]
            #expect(throws: ValidationError.self, "\(json)") { try Call.parse(argv).makeRequest() }
        }
        #expect(throws: ValidationError.self) { try Call.parse(["session.overlay.call", "--args", #"{"method":"a.b"}"#]).makeRequest() }
        #expect(throws: ValidationError.self) { try Call.parse(["session.split", "--args", #"{"params":{}}"#]).makeRequest() }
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
