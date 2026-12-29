import Foundation

/// PageEvent is a validated `agterm.emit`: an event name shaped like an exposed method, and the JSON sent with it.
public struct PageEvent: Equatable, Sendable {
    /// maxBytes bounds the name and the data's JSON text together, so the largest `events.read` batch stays under the
    /// 64 MiB a client reads even when encoding it again makes the text four times longer.
    public static let maxBytes = 16 * 1024
    // an event sits deeper in a reply than `result.value`, and one the client cannot decode ends its whole stream
    static let maxDepth = 64

    /// name is `group.event`.
    public let name: String
    let data: PageEventData?

    /// parse validates what a page sent; `json` is its data as JSON text.
    public static func parse(name: String, json: String?) -> Result<PageEvent, PageEventError> {
        guard name.utf8.count + (json?.utf8.count ?? 0) <= maxBytes else { return .failure(.tooLarge) }
        guard PageCall.isMethod(name) else { return .failure(.invalidName) }
        guard let json else { return .success(PageEvent(name: name, data: nil)) }
        let bytes = Data(json.utf8)
        guard let data = try? JSONDecoder().decode(ControlJSON.self, from: bytes), data.isEncodable(within: maxDepth) else {
            return .failure(.invalidData)
        }
        return .success(PageEvent(name: name, data: .serialized(bytes)))
    }
}

/// PageEventError is why an `agterm.emit` was refused.
public enum PageEventError: Error, Equatable, Sendable {
    case invalidName
    case invalidData
    case tooLarge

    public var message: String {
        switch self {
        case .invalidName: "emit: the event name must be group.event, without spaces or colons"
        case .invalidData: "emit: the data must be JSON nested at most \(PageEvent.maxDepth) levels deep"
        case .tooLarge: "emit: the event name and data are larger than \(PageEvent.maxBytes) bytes"
        }
    }
}

// Keep only validated UTF-8 in the ring and hook queues. A reader already has the decoded value.
enum PageEventData: Codable, Sendable, Equatable {
    case serialized(Data)
    case decoded(ControlJSON)

    var value: ControlJSON {
        get throws {
            switch self {
            case .serialized(let bytes): try JSONDecoder().decode(ControlJSON.self, from: bytes)
            case .decoded(let data): data
            }
        }
    }

    init(from decoder: any Decoder) throws {
        self = .decoded(try ControlJSON(from: decoder))
    }

    func encode(to encoder: any Encoder) throws {
        try value.encode(to: encoder)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        (try? lhs.value) == (try? rhs.value)
    }
}
