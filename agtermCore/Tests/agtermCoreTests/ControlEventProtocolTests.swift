import Foundation
import Testing
@testable import agtermCore

struct ControlEventProtocolTests {
    private let run = UUID(uuidString: "CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1")!

    @Test func everyEventKindAndPayloadRoundTrips() throws {
        let events = [
            ControlEvent(seq: 1, ts: 1.25, kind: .status, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "blocked", pane: "right",
                                                      blink: true, color: "#aabbcc")),
            ControlEvent(seq: 2, ts: 2.5, kind: .notify, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", title: "Done", body: "tests passed")),
            ControlEvent(seq: 3, ts: 3.5, kind: .sessionCreated, window: "win", workspace: "work",
                         session: "created", payload: ControlEventPayload(name: "new")),
            ControlEvent(seq: 4, ts: 4.5, kind: .sessionClosed, window: "win", workspace: "work",
                         session: "closed", payload: ControlEventPayload(name: "old")),
            ControlEvent(seq: 5, ts: 5.5, kind: .treeChanged, window: "win"),
            ControlEvent(seq: 6, ts: 6.5, kind: .paneSplit, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "shown")),
            ControlEvent(seq: 7, ts: 7.5, kind: .paneScratch, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "hidden")),
            ControlEvent(seq: 8, ts: 8.5, kind: .status, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "blocked", previous: "active")),
            ControlEvent(seq: 9, ts: 9.5, kind: .remoteOpened, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "far", host: "buildbox", remoteSessionID: "r1")),
            ControlEvent(seq: 10, ts: 10.5, kind: .remoteClosed, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "far", host: "buildbox", remoteSessionID: "r1")),
            ControlEvent(seq: 11, ts: 11.5, kind: .sessionSelected, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", previous: "before")),
            ControlEvent(seq: 12, ts: 12.5, kind: .appLaunched),
            ControlEvent(seq: 13, ts: 13.5, kind: .paneFocused, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "right", paneID: "tok")),
            ControlEvent(seq: 14, ts: 14.5, kind: .message, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", paneID: "tok", from: "S:Q", messageID: "m1")),
            ControlEvent(seq: 15, ts: 15.5, kind: .openerRun, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "left", host: "box",
                                                      path: "/a.md", selector: "*.md")),
            ControlEvent(seq: 16, ts: 16.5, kind: .progress, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "left", state: "set", transition: "started",
                                                      percent: 42)),
        ]

        let data = try JSONEncoder().encode(events)
        let decoded = try JSONDecoder().decode([ControlEvent].self, from: data)

        #expect(decoded == events)
        let json = String(decoding: data, as: UTF8.self)
        for kind in ControlEventKind.allCases {
            #expect(json.contains("\"kind\":\"" + kind.rawValue + "\""))
        }
    }

    @Test func everyEventKindMatchesGoldenWireShape() throws {
        let events = [
            ControlEvent(seq: 1, ts: 1.25, kind: .status, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "blocked", pane: "right",
                                                      blink: true, color: "#aabbcc", shape: "triangle")),
            ControlEvent(seq: 2, ts: 2.5, kind: .notify, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", title: "Done", body: "tests passed")),
            ControlEvent(seq: 3, ts: 3.5, kind: .sessionCreated, window: "win", workspace: "work",
                         session: "created", payload: ControlEventPayload(name: "new")),
            ControlEvent(seq: 4, ts: 4.5, kind: .sessionClosed, window: "win", workspace: "work",
                         session: "closed", payload: ControlEventPayload(name: "old")),
            ControlEvent(seq: 5, ts: 5.5, kind: .treeChanged, window: "win"),
            ControlEvent(seq: 6, ts: 6.5, kind: .paneSplit, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "shown")),
            ControlEvent(seq: 7, ts: 7.5, kind: .paneScratch, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "hidden")),
            ControlEvent(seq: 8, ts: 8.5, kind: .status, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", status: "blocked", previous: "active")),
            ControlEvent(seq: 9, ts: 9.5, kind: .remoteOpened, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "far", host: "buildbox", remoteSessionID: "r1")),
            ControlEvent(seq: 10, ts: 10.5, kind: .remoteClosed, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "far", host: "buildbox", remoteSessionID: "r1")),
            ControlEvent(seq: 11, ts: 11.5, kind: .sessionSelected, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", previous: "before")),
            ControlEvent(seq: 12, ts: 12.5, kind: .appLaunched),
            ControlEvent(seq: 13, ts: 13.5, kind: .paneFocused, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "right", paneID: "tok")),
            ControlEvent(seq: 14, ts: 14.5, kind: .message, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", paneID: "tok", from: "S:Q", messageID: "m1")),
            ControlEvent(seq: 15, ts: 15.5, kind: .openerRun, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "left", host: "box",
                                                      path: "/a.md", selector: "*.md")),
            ControlEvent(seq: 16, ts: 16.5, kind: .progress, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "left", state: "set", transition: "started",
                                                      percent: 42)),
            ControlEvent(seq: 17, ts: 17.5, kind: .progress, window: "win", workspace: "work", session: "sess",
                         payload: ControlEventPayload(name: "api", pane: "right", transition: "cleared", reason: "expired")),
        ]
        let expected = [
            ##"{"kind":"status","payload":{"blink":true,"color":"#aabbcc","name":"api","pane":"right","##
                + ##""shape":"triangle","status":"blocked"},"seq":1,"session":"sess","ts":1.25,"window":"win","workspace":"work"}"##,
            ##"{"kind":"notify","payload":{"body":"tests passed","name":"api","title":"Done"},"seq":2,"session":"sess","ts":2.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"session.created","payload":{"name":"new"},"seq":3,"session":"created","ts":3.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"session.closed","payload":{"name":"old"},"seq":4,"session":"closed","ts":4.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"tree.changed","payload":{},"seq":5,"ts":5.5,"window":"win"}"##,
            ##"{"kind":"pane.split","payload":{"name":"api","status":"shown"},"seq":6,"session":"sess","ts":6.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"pane.scratch","payload":{"name":"api","status":"hidden"},"seq":7,"session":"sess","ts":7.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"status","payload":{"name":"api","previous":"active","status":"blocked"},"seq":8,"session":"sess","ts":8.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"remote.opened","payload":{"host":"buildbox","name":"far","remoteSessionID":"r1"},"seq":9,"session":"sess","ts":9.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"remote.closed","payload":{"host":"buildbox","name":"far","remoteSessionID":"r1"},"seq":10,"session":"sess","ts":10.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"session.selected","payload":{"name":"api","previous":"before"},"seq":11,"session":"sess","ts":11.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"app.launched","payload":{},"seq":12,"ts":12.5}"##,
            ##"{"kind":"pane.focused","payload":{"name":"api","pane":"right","paneID":"tok"},"seq":13,"session":"sess","ts":13.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"message","payload":{"from":"S:Q","messageID":"m1","name":"api","paneID":"tok"},"seq":14,"session":"sess","ts":14.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"opener.run","payload":{"host":"box","name":"api","pane":"left","path":"\/a.md","selector":"*.md"},"seq":15,"session":"sess","ts":15.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"progress","payload":{"name":"api","pane":"left","percent":42,"state":"set","transition":"started"},"##
                + ##""seq":16,"session":"sess","ts":16.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"progress","payload":{"name":"api","pane":"right","reason":"expired","transition":"cleared"},"##
                + ##""seq":17,"session":"sess","ts":17.5,"window":"win","workspace":"work"}"##,
        ]

        #expect(try events.map(canonicalJSON) == expected)
    }

    @Test func statusPayloadRoundTripsShapeAndOmitsItWhenNil() throws {
        let shaped = ControlEvent(seq: 1, ts: 1.5, kind: .status, window: "win", session: "sess",
                                  payload: ControlEventPayload(status: "blocked", shape: "triangle"))
        let plain = ControlEvent(seq: 2, ts: 2.5, kind: .status, window: "win", session: "sess",
                                 payload: ControlEventPayload(status: "blocked"))

        let shapedData = try JSONEncoder().encode(shaped)
        #expect(try JSONDecoder().decode(ControlEvent.self, from: shapedData) == shaped)
        #expect(try JSONDecoder().decode(ControlEvent.self, from: shapedData).payload.shape == "triangle")

        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        #expect(!plainJSON.contains("shape"), "a nil shape must be omitted from the payload; got \(plainJSON)")
        #expect(!plainJSON.contains("previous"), "a nil previous must be omitted from the payload; got \(plainJSON)")
    }

    @Test func hooksCommandsAndResultRoundTripOnTheWire() throws {
        for (command, raw) in [(Command.hooksReload, "hooks.reload"), (Command.hooksList, "hooks.list")] {
            let data = try JSONEncoder().encode(ControlRequest(cmd: command))
            #expect(String(decoding: data, as: UTF8.self).contains("\"cmd\":\"\(raw)\""))
            #expect(try JSONDecoder().decode(ControlRequest.self, from: data).cmd == command)
        }
        let payload = ControlHooks(path: "/cfg/hooks.conf", diagnostics: [], hooks: [])
        let response = ControlResponse(ok: true, result: ControlResult(hooks: payload))
        let data = try JSONEncoder().encode(response)
        #expect(try JSONDecoder().decode(ControlResponse.self, from: data) == response)
        let bare = String(decoding: try JSONEncoder().encode(ControlResponse(ok: true, result: ControlResult(count: 0))),
                          as: UTF8.self)
        #expect(!bare.contains("hooks"))
    }

    @Test func hooksReadBackRoundTripsAndOmitsIdleFields() throws {
        let idle = ControlHookEntry(kind: "status", command: "~/s.sh", line: 3)
        let busy = ControlHookEntry(kind: "notify", command: "echo x | cat", line: 5, runningPid: 4242,
                                    elapsedSeconds: 1.5, pending: 2, dropped: 7, lastFailure: "exit 1")
        let hooks = ControlHooks(path: "/cfg/hooks.conf",
                                 diagnostics: [ControlKeymapDiagnostic(line: 9, message: "unknown verb 'x'")],
                                 hooks: [idle, busy])

        let data = try JSONEncoder().encode(hooks)
        #expect(try JSONDecoder().decode(ControlHooks.self, from: data) == hooks)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let idleJSON = String(decoding: try encoder.encode(idle), as: UTF8.self)
        #expect(idleJSON == ##"{"command":"~/s.sh","dropped":0,"kind":"status","line":3,"pending":0}"##)
    }

    @Test func optionalEventAndPayloadFieldsAreOmitted() throws {
        let event = ControlEvent(seq: 1, ts: 10, kind: .treeChanged, window: "win")
        let data = try JSONEncoder().encode(event)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try #require(object["payload"] as? [String: Any])

        #expect(object["workspace"] == nil)
        #expect(object["session"] == nil)
        #expect(payload.isEmpty)
    }

    @Test func bootstrapAndPopulatedBatchesRoundTripInResults() throws {
        let bootstrap = ControlEventBatch(run: run, next: 41, items: [])
        let event = ControlEvent(seq: 42, ts: 42.25, kind: .status, window: "win", workspace: "work",
                                 session: "sess", payload: ControlEventPayload(name: "api", status: "active"))
        let populated = ControlEventBatch(run: run, next: 42, items: [event])

        for batch in [bootstrap, populated] {
            let response = ControlResponse(ok: true, result: ControlResult(events: batch))
            let data = try JSONEncoder().encode(response)
            #expect(try JSONDecoder().decode(ControlResponse.self, from: data) == response)
        }
    }

    @Test func errorResponseCanCarryCurrentEventAnchor() throws {
        let anchor = ControlEventBatch(run: run, next: 99, items: [])
        let response = ControlResponse(ok: false, result: ControlResult(events: anchor),
                                       error: ControlEventReadError.cursorExpired.rawValue)

        let data = try JSONEncoder().encode(response)
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: data)

        #expect(decoded == response)
        #expect(decoded.result?.events == anchor)
        #expect(try canonicalJSON(response) ==
            #"{"error":"event cursor expired","ok":false,"result":{"events":{"items":[],"next":99,"run":"CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1"}}}"#)
    }

    @Test func eventReadRequestKeepsKindsAsRawStringsOnTheWire() throws {
        let request = ControlRequest(cmd: .eventsRead,
                                     args: ControlArgs(after: "7", run: run.uuidString,
                                                       kinds: ["status", "future.kind"], limit: 250))

        let data = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: data)

        #expect(decoded == request)
        #expect(decoded.args?.kinds == ["status", "future.kind"])
    }

    private func canonicalJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
