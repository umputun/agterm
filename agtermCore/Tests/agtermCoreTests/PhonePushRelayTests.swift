import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import agtermCore

struct PhonePushRelayTests {
    final class Captured: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [URLRequest] = []

        func add(_ request: URLRequest) { lock.withLock { stored.append(request) } }
        var requests: [URLRequest] { lock.withLock { stored } }
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []

        func add(_ line: String) { lock.withLock { stored.append(line) } }
        var all: [String] { lock.withLock { stored } }
    }

    static let alert = PhonePush.Alert(registration: "reg_1", hostName: "studio", sessionName: "build", window: "w", session: "s",
                                       pane: "p", question: nil, expiresIn: 600)

    @Test func anAlertIsPostedAsJSONToTheRelayWithoutAnAbsentQuestion() async throws {
        let captured = Captured()
        let send = PhonePushRelay.sender(url: PhonePushRelay.url) { request in
            captured.add(request)
            return .success((200, Data()))
        }
        #expect(await send(Self.alert) == .sent)

        let request = try #require(captured.requests.first)
        #expect(request.url == URL(string: "https://push.agterm.com/push"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.timeoutInterval == PhonePushRelay.timeout)
        let data = try #require(request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(body.keys) == ["registration", "hostName", "sessionName", "window", "session", "pane", "expiresIn"])
        #expect(body["expiresIn"] as? Int == 600)
    }

    @Test(arguments: [(200, "", PhonePush.Answer.sent), (410, "", .unregistered), (403, #"{"error":"bad registration"}"#, .unregistered),
                      (403, "<html>forbidden</html>", .failed), (403, "", .failed), (429, "", .failed), (502, "", .failed)]
                     as [(Int, String, PhonePush.Answer)])
    func theRelaysAnswerMapsToAnAnswer(_ status: Int, _ body: String, _ answer: PhonePush.Answer) {
        #expect(PhonePushRelay.answer((status, Data(body.utf8))) == answer)
    }

    @Test func noResponseIsAFailure() {
        #expect(PhonePushRelay.answer(nil) == .failed)
    }

    @Test(arguments: [200, 410])
    func anAlertTheRelayTookOrRefusedForGoodLogsNothing(_ status: Int) async {
        let lines = Lines()
        let send = PhonePushRelay.sender(url: PhonePushRelay.url, transport: { _ in .success((status, Data())) }, log: lines.add)
        _ = await send(Self.alert)
        #expect(lines.all.isEmpty)
    }

    @Test func aFailedAlertLogsTheRelaysStatusAndNotItsBody() async {
        let lines = Lines()
        let send = PhonePushRelay.sender(url: PhonePushRelay.url, transport: { _ in .success((502, Data("reg_1".utf8))) }, log: lines.add)
        #expect(await send(Self.alert) == .failed)
        #expect(lines.all == ["the relay answered 502"])
    }

    @Test func anAlertWithNoResponseLogsTheTransportError() async throws {
        let lines = Lines()
        let send = PhonePushRelay.sender(url: PhonePushRelay.url, transport: { _ in .failure(URLError(.secureConnectionFailed)) },
                                         log: lines.add)
        #expect(await send(Self.alert) == .failed)
        let line = try #require(lines.all.first)
        #expect(lines.all.count == 1)
        #expect(line.hasPrefix("no response: "))
        #expect(!line.contains("reg_1"))
    }
}
