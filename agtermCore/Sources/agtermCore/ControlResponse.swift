/// ControlErrorCode is the stable name of a failure, for scripts to match instead of `error`'s wording. Open, so a client
/// still decodes a reply carrying a code added after it was built.
public struct ControlErrorCode: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let invalidArgs = ControlErrorCode(rawValue: "invalid_args")
    /// noService: no page that can take calls here, or none with that id.
    public static let noService = ControlErrorCode(rawValue: "no_service")
    /// notReady: the page's document has not finished loading.
    public static let notReady = ControlErrorCode(rawValue: "not_ready")
    public static let noMethod = ControlErrorCode(rawValue: "no_method")
    /// failed: the page failed to load, the handler threw or its answer wasn't JSON.
    public static let failed = ControlErrorCode(rawValue: "failed")
    public static let busy = ControlErrorCode(rawValue: "busy")
    public static let tooLarge = ControlErrorCode(rawValue: "too_large")
    /// timeout: no answer in time. The handler may still have done its work.
    public static let timeout = ControlErrorCode(rawValue: "timeout")
    /// gone: the page closed or loaded another document during the call.
    public static let gone = ControlErrorCode(rawValue: "gone")
}

/// The single response written back per connection. `ok` gates `result` (on success) vs `error`.
public struct ControlResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public var result: ControlResult?
    public var error: String?
    /// unanswered marks an error of a host that did not answer in time, where the same request may work later.
    public var unanswered: Bool?
    /// code names the failure of a `session.overlay.call`; every other command omits it.
    public var code: ControlErrorCode?

    public init(ok: Bool, result: ControlResult? = nil, error: String? = nil, unanswered: Bool? = nil,
                code: ControlErrorCode? = nil) {
        self.ok = ok
        self.result = result
        self.error = error
        self.unanswered = unanswered
        self.code = code
    }

    /// refusesUnknown names the reply an app predating `command` gives: it cannot decode the command, so it
    /// refused the request before doing anything. Every other error is the server's own.
    public func refusesUnknown(_ command: Command) -> Bool {
        guard !ok, let error else { return false }
        return error.hasPrefix("invalid request:") && error.contains(command.rawValue)
    }
}
