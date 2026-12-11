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
}
