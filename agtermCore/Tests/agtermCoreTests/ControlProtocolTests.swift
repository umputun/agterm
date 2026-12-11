import Foundation
import Testing
@testable import agtermCore

struct ControlProtocolTests {
    // round-trip a request through JSON and back, asserting equality with the original.
    private func roundTrip(_ request: ControlRequest) throws -> ControlRequest {
        let data = try JSONEncoder().encode(request)
        return try JSONDecoder().decode(ControlRequest.self, from: data)
    }

    private func roundTrip(_ response: ControlResponse) throws -> ControlResponse {
        let data = try JSONEncoder().encode(response)
        return try JSONDecoder().decode(ControlResponse.self, from: data)
    }

    @Test func askOpenRoundTripsEveryArgument() throws {
        let request = ControlRequest(
            cmd: .askOpen, target: "session-id",
            args: ControlArgs(
                follow: true, message: "Keep the current changes?",
                buttons: [
                    ControlAskButton(id: "save", label: "Save", hotkey: "s"),
                    ControlAskButton(id: "cancel", label: "Not now"),
                    ControlAskButton(id: "discard", label: "Discard", hotkey: "d"),
                ],
                defaultButton: "save", destructiveButton: "discard", style: "gui", align: "left",
                window: "window-id", pane: "right", paneID: "pane-id", title: "Unsaved changes"
            )
        )
        let json = """
        {"cmd":"ask.open","target":"session-id","args":{
            "title":"Unsaved changes","message":"Keep the current changes?","follow":true,
            "buttons":[
                {"id":"save","label":"Save","hotkey":"s"},
                {"id":"cancel","label":"Not now"},
                {"id":"discard","label":"Discard","hotkey":"d"}
            ],
            "defaultButton":"save","destructiveButton":"discard","style":"gui","align":"left",
            "window":"window-id","pane":"right","paneID":"pane-id"
        }}
        """

        #expect(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8)) == request)
        #expect(try roundTrip(request) == request)
    }

    @Test(arguments: [
        (ControlAskResult(result: .pending), #"{"ok":true,"result":{"ask":{"result":"pending"}}}"#),
        (ControlAskResult(result: .answered, id: "save", label: "Save", index: 0),
         #"{"ok":true,"result":{"ask":{"result":"answered","id":"save","label":"Save","index":0}}}"#),
        (ControlAskResult(result: .cancelled), #"{"ok":true,"result":{"ask":{"result":"cancelled"}}}"#),
        (ControlAskResult(result: .escaped), #"{"ok":true,"result":{"ask":{"result":"escaped"}}}"#),
    ])
    func askResultRoundTripsEveryOutcomeShape(ask: ControlAskResult, json: String) throws {
        let response = ControlResponse(ok: true, result: ControlResult(ask: ask))
        let encoded = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(response)) as? NSDictionary)
        let expected = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)

        #expect(encoded == expected)
        #expect(try roundTrip(response) == response)
    }

    @Test func sessionStatusRawStringMapsToCommandAndArgs() throws {
        let json = #"{"cmd":"session.status","args":{"status":"blocked"}}"#
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))
        #expect(decoded.cmd == .sessionStatus)
        #expect(decoded.args?.status == "blocked")
        #expect(decoded.args?.blink == nil)
        #expect(decoded.args?.autoReset == nil)
    }

    @Test func treeSessionNodeEncodesRealizedFalseRatherThanOmittingIt() throws {
        let session = ControlSessionNode(id: "s1", name: "shell", cwd: "/tmp", active: true, split: false,
                                         realized: false)
        let json = String(data: try JSONEncoder().encode(session), encoding: .utf8) ?? ""
        // false is the answer a caller needs most - a session with no terminal - so it must not be dropped
        // the way a nil optional is. Omission means "server predates the field", which is a different thing.
        #expect(json.contains("\"realized\":false"), "realized:false must survive encoding; got \(json)")
    }

    // an app deployed but not restarted still serves a tree without the markdown key to a newer CLI.
    @Test func controlHudNodeFromAnOlderServerDecodesAsPlain() throws {
        let raw = #"{"message":"working","spinner":"none","position":"center","hideAfter":0}"#

        let hud = try JSONDecoder().decode(ControlHudNode.self, from: Data(raw.utf8))

        #expect(hud.markdown == false)
        #expect(hud.fontSize == nil)
    }

    // an app deployed but not restarted still serves page nodes without the chromeless key to a newer CLI.
    @Test func controlHtmlOverlayNodeFromAnOlderServerDecodesWithItsStrip() throws {
        let raw = #"{"file":"/tmp/r.html","state":"loaded","javascript":false}"#

        let node = try JSONDecoder().decode(ControlHtmlOverlayNode.self, from: Data(raw.utf8))

        #expect(node.chromeless == false)
        #expect(node.persistent == false)
        #expect(node.file == "/tmp/r.html")
    }

    @Test func treeSessionNodeToleratesMissingSurfaces() throws {
        // a pre-`surface.zoom` server omits the key entirely, so it must decode as nil.
        let raw = #"{"id":"s1","name":"shell","cwd":"/tmp","active":true,"split":false,"# +
            #""overlay":false,"scratch":false,"flagged":false}"#
        let decoded = try JSONDecoder().decode(ControlSessionNode.self, from: Data(raw.utf8))
        #expect(decoded.surfaces == nil)

        let json = String(data: try JSONEncoder().encode(decoded), encoding: .utf8) ?? ""
        #expect(!json.contains("surfaces"), "nil surfaces must be omitted from the JSON; got \(json)")
    }

    @Test func requestUsesExpectedWireFieldNames() throws {
        let request = ControlRequest(cmd: .sessionType, target: "9f3c", args: ControlArgs(text: "ls\n", select: true))
        let json = try #require(String(data: JSONEncoder().encode(request), encoding: .utf8))
        #expect(json.contains("\"cmd\":\"session.type\""))
        #expect(json.contains("\"target\":\"9f3c\""))
        #expect(json.contains("\"args\":"))
        #expect(json.contains("\"text\":\"ls\\n\""))
        #expect(json.contains("\"select\":true"))
    }

    private static let liveResetOutcome = LiveReset.Outcome(
        panes: LiveReset.PaneCounts(confirmed: 3, killed: 2, gone: 0, skipped: 0), unconfirmed: [UUID()],
        sessions: LiveReset.SessionCounts(affected: 2, reset: 1, partial: 1, unconfirmed: 1), inventoryFailed: false)
}
