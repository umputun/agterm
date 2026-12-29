import Foundation
import Testing
@testable import agtermCore

struct PageEventTests {
    private static func nested(_ depth: Int) -> String {
        String(repeating: "[", count: depth) + String(repeating: "]", count: depth)
    }

    @Test(arguments: ["", "comments", "comments.", ".changed", "a.b.c", "a b.c", "page:a.b", "a.b\n", "a.\u{202e}b"])
    func aNameNoMethodCouldHaveIsRefused(_ name: String) {
        #expect(PageEvent.parse(name: name, json: nil) == .failure(.invalidName))
    }

    @Test func dataThatIsNotBoundedJSONIsRefused() {
        for json in ["", "{", "undefined", "NaN", #""\ud800""#, "1 2", Self.nested(PageEvent.maxDepth + 2), Self.nested(5000)] {
            #expect(PageEvent.parse(name: "a.b", json: json) == .failure(.invalidData), "\(json.prefix(20))")
        }
        let room = PageEvent.maxBytes - "a.b".utf8.count
        let fits = "\"" + String(repeating: "x", count: room - 2) + "\""
        #expect(throws: Never.self) { try PageEvent.parse(name: "a.b", json: fits).get() }
        #expect(PageEvent.parse(name: "a.b", json: fits + " ") == .failure(.tooLarge))
        // two bytes each, so a count of characters would let it through
        #expect(PageEvent.parse(name: "a.b", json: "\"" + String(repeating: "é", count: room / 2) + "\"") == .failure(.tooLarge))
    }

    @MainActor @Test func aDenseArrayStaysSerializedInHistory() throws {
        let json = "[" + String(repeating: "0,", count: 7999) + "0]"
        let event = try PageEvent.parse(name: "chart.samples", json: json).get()
        var payload = ControlEventPayload()
        payload.data = event.data
        let run = UUID()
        let ring = ControlEventRing(runID: run)
        ring.append(ControlEventDraft(kind: .page, payload: payload))
        let cursor = ControlEventCursor(run: run, after: 0)
        guard case .batch(let batch) = ring.read(cursor: cursor),
              case .serialized(let bytes) = batch.items.first?.payload.data else {
            Issue.record("the ring retained decoded samples")
            return
        }
        #expect(bytes == Data(json.utf8))
        let wire = try JSONEncoder().encode(batch)
        let received = try JSONDecoder().decode(ControlEventBatch.self, from: wire)
        #expect(received.items.first?.payload.pageData == .array(Array(repeating: .integer(0), count: 8000)))
    }

    // one event a client cannot decode ends its stream, and with it every other event it was waiting for
    @Test func theDeepestDataAPageCanSendStillDecodesInABatch() throws {
        let accepted = try PageEvent.parse(name: "a.b", json: Self.nested(PageEvent.maxDepth + 1)).get()
        var payload = ControlEventPayload()
        payload.data = accepted.data
        let batch = ControlEventBatch(run: UUID(), next: 1, items: [ControlEvent(seq: 1, ts: 1, kind: .page, payload: payload)])
        let reply = try JSONEncoder().encode(ControlResponse(ok: true, result: ControlResult(events: batch)))
        #expect(try JSONDecoder().decode(ControlResponse.self, from: reply).result?.events == batch)
    }
}
