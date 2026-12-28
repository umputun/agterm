import Foundation

/// PageCall is a validated `session.overlay.call`: a method a page registered, and the JSON object passed to it.
public struct PageCall: Equatable, Sendable {
    public let pageID: UUID
    /// method is `group.method`, matched exactly.
    public let method: String
    public let params: [String: ControlJSON]

    /// parse is the one validation the CLI and the dispatcher share. An omitted `params` is `{}`; null is refused.
    public static func parse(_ request: ControlRequest) -> Result<PageCall, PageCallError> {
        if let invalid = request.invalidCall { return .failure(invalid) }
        guard let target = request.target, let pageID = fullUUID(target) else {
            return .failure(PageCallError("target must be a full page UUID"))
        }
        guard let args = request.args, let method = args.method else { return .failure(PageCallError("a method string is required")) }
        var expected = ControlArgs()
        expected.method = args.method
        expected.params = args.params
        guard args == expected else { return .failure(PageCallError("only method and params are accepted")) }
        guard isMethod(method) else { return .failure(PageCallError("method must be group.method")) }
        guard args.params?.isEncodable != false else { return .failure(PageCallError("params cannot be sent as JSON")) }
        switch args.params {
        case nil: return .success(PageCall(pageID: pageID, method: method, params: [:]))
        case .object(let params): return .success(PageCall(pageID: pageID, method: method, params: params))
        default: return .failure(PageCallError("params must be a JSON object"))
        }
    }

    private static func fullUUID(_ text: String) -> UUID? {
        text.utf8.count == 36 ? UUID(uuidString: text) : nil
    }

    private static func isMethod(_ method: String) -> Bool {
        let parts = method.split(separator: ".", omittingEmptySubsequences: false)
        let excluded = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: ":"))
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && method.rangeOfCharacter(from: excluded) == nil
    }
}

/// PageCallError is why a `session.overlay.call` was refused as `invalid_args`.
public struct PageCallError: Error, Equatable, Sendable {
    public let message: String

    // never `invalid request:`, which `ControlResponse.refusesUnknown` reads as an app too old for the command
    init(_ reason: String) {
        message = "\(Command.sessionOverlayCall.rawValue): \(reason)"
    }
}

/// PageCallOutcome is what a page call came to. A handler answering `false` or `{"ok":false}` is a `value`.
public enum PageCallOutcome: Equatable, Sendable {
    case value(ControlJSON)
    case failure(ControlErrorCode, String)
}

/// PageCallArguments decodes the `args` of a `session.overlay.call`, refusing keys `ControlArgs` would drop, a null one included.
package struct PageCallArguments: Decodable {
    package static let keys: Set<String> = ["method", "params"]
    package let args: ControlArgs

    package init(from decoder: any Decoder) throws {
        guard let container = try? decoder.container(keyedBy: AnyKey.self) else { throw PageCallError("args must be a JSON object") }
        try container.refuseKeys(outside: Self.keys)
        guard let method = try? container.decode(String.self, forKey: AnyKey("method")) else {
            throw PageCallError("a method string is required")
        }
        var args = ControlArgs()
        args.method = method
        do {
            args.params = try container.decodeIfPresent(ControlJSON.self, forKey: AnyKey("params"))
        } catch {
            throw PageCallError("params cannot be read as JSON")
        }
        self.args = args
    }
}

extension ControlRequest {
    /// decodeCall reads a `session.overlay.call` envelope, refusing any key beside `cmd`, `target` and `args`.
    static func decodeCall(from decoder: any Decoder) throws(PageCallError) -> (target: String, args: ControlArgs) {
        do {
            let container = try decoder.container(keyedBy: AnyKey.self)
            try container.refuseKeys(outside: ["cmd", "target", "args"])
            guard let target = try? container.decode(String.self, forKey: AnyKey("target")) else {
                throw PageCallError("target must be a full page UUID")
            }
            return (target, try container.decode(PageCallArguments.self, forKey: AnyKey("args")).args)
        } catch let error as PageCallError {
            throw error
        } catch {
            throw PageCallError("args must be a JSON object")
        }
    }
}

private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue _: Int) { nil }
}

private extension KeyedDecodingContainer where Key == AnyKey {
    func refuseKeys(outside allowed: Set<String>) throws {
        if let key = allKeys.map(\.stringValue).filter({ !allowed.contains($0) }).min() {
            throw PageCallError("\(key) is not accepted")
        }
    }
}
