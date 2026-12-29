import Foundation
import Testing
@testable import agtermCore

struct ControlEventProtocolTests {
    private let run = UUID(uuidString: "CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1")!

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
            pageEvent(seq: 18, data: .object(["revision": .integer(3), "tags": .array([.object(["ok": .bool(true)]), .null])])),
            pageEvent(seq: 19, data: nil),
            pageEvent(seq: 20, data: .null),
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
            ##"{"kind":"page","payload":{"data":{"revision":3,"tags":[{"ok":true},null]},"event":"comments.changed","instance":"i1","page":"p1"},"##
                + ##""seq":18,"session":"sess","ts":1.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"page","payload":{"event":"comments.changed","instance":"i1","page":"p1"},"seq":19,"session":"sess","ts":1.5,"window":"win","workspace":"work"}"##,
            ##"{"kind":"page","payload":{"data":null,"event":"comments.changed","instance":"i1","page":"p1"},"##
                + ##""seq":20,"session":"sess","ts":1.5,"window":"win","workspace":"work"}"##,
        ]

        #expect(try events.map(canonicalJSON) == expected)
        // `events --json` prints what it decoded, so a null must not come back as no data
        #expect(try expected.suffix(3).map { try JSONDecoder().decode(ControlEvent.self, from: Data($0.utf8)) } == Array(events.suffix(3)))
    }

    private func pageEvent(seq: UInt64, data: ControlJSON?) -> ControlEvent {
        var payload = ControlEventPayload()
        payload.page = "p1"
        payload.instance = "i1"
        payload.event = "comments.changed"
        payload.data = data.map(PageEventData.decoded)
        return ControlEvent(seq: seq, ts: 1.5, kind: .page, window: "win", workspace: "work", session: "sess", payload: payload)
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

    private func canonicalJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
