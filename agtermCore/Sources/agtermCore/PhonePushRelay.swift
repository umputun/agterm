import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// PhonePushRelay posts `PhonePush` alerts to agterm's push relay, which forwards them to APNs.
public enum PhonePushRelay {
    public static let url = URL(string: "https://push.agterm.com/push")!
    static let timeout: TimeInterval = 15

    /// Reply is the relay's HTTP status and body, or the error that kept any response from coming.
    typealias Reply = Result<(status: Int, body: Data), any Error>
    typealias Transport = @Sendable (URLRequest) async -> Reply

    /// sender posts each alert as JSON to the relay; anything but the relay's known answers is `failed`, and `log` gets the
    /// reason for each failed alert, never its contents.
    public static func sender(log: (@Sendable (String) -> Void)? = nil) -> PhonePush.Sender {
        sender(url: url, transport: post, log: log)
    }

    static func sender(url: URL, transport: @escaping Transport, log: (@Sendable (String) -> Void)? = nil) -> PhonePush.Sender {
        { alert in
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(alert)
            let reply = await transport(request)
            let verdict = answer(try? reply.get())
            if verdict == .failed { log?(failure(reply)) }
            return verdict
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

    /// failure names why an alert was not sent: the relay's status, or the error when no response came.
    static func failure(_ reply: Reply) -> String {
        switch reply {
        case .success(let response): "the relay answered \(response.status)"
        case .failure(let error): "no response: \(error.localizedDescription)"
        }
    }

    @Sendable static func post(_ request: URLRequest) async -> Reply {
        await withCheckedContinuation { done in
            URLSession.shared.dataTask(with: request) { data, response, error in
                guard let http = response as? HTTPURLResponse else {
                    return done.resume(returning: .failure(error ?? URLError(.badServerResponse)))
                }
                done.resume(returning: .success((http.statusCode, data ?? Data())))
            }.resume()
        }
    }
}
