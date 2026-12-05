import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// PhonePushRelay posts `PhonePush` alerts to agterm's push relay, which forwards them to APNs.
public enum PhonePushRelay {
    public static let url = URL(string: "https://push.agterm.com/push")!
    static let timeout: TimeInterval = 15

    /// Transport sends one request and returns its HTTP status and body, nil when no response came.
    typealias Transport = @Sendable (URLRequest) async -> (status: Int, body: Data)?

    /// sender posts each alert as JSON to the relay; anything but the relay's known answers is `failed`.
    public static func sender() -> PhonePush.Sender { sender(url: url, transport: post) }

    static func sender(url: URL, transport: @escaping Transport) -> PhonePush.Sender {
        { alert in
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(alert)
            return answer(await transport(request))
        }
    }

    /// answer reads the relay's reply: 410 is APNs refusing the device for good and a 403 carrying the relay's own
    /// `bad registration` is a registration it can no longer open, so both need a new registration from the phone.
    /// Any other 403 may come from Cloudflare's edge, and must not drop a valid registration.
    static func answer(_ reply: (status: Int, body: Data)?) -> PhonePush.Answer {
        switch reply?.status {
        case 200: .sent
        case 410: .unregistered
        case 403 where (try? JSONDecoder().decode([String: String].self, from: reply?.body ?? Data()))?["error"] == "bad registration":
            .unregistered
        default: .failed
        }
    }

    @Sendable static func post(_ request: URLRequest) async -> (status: Int, body: Data)? {
        await withCheckedContinuation { done in
            URLSession.shared.dataTask(with: request) { data, response, _ in
                done.resume(returning: (response as? HTTPURLResponse).map { ($0.statusCode, data ?? Data()) })
            }.resume()
        }
    }
}
