import Foundation

/// SnoozeRequest is a validated `session.snooze`: a return time, a wake mode, or both.
public struct SnoozeRequest: Equatable, Sendable {
    public let until: Date?
    public let wake: SnoozeWakeMode?

    public init(until: Date?, wake: SnoozeWakeMode?) {
        self.until = until
        self.wake = wake
    }

    /// words are the request's `session snooze` flags, the absolute `--until` every hop passes on unchanged.
    var words: [String] {
        (until.map { ["--until=" + String($0.timeIntervalSince1970)] } ?? []) + (wake.map { ["--wake=" + $0.rawValue] } ?? [])
    }
}

extension ControlDispatcher {
    /// snoozeRequest validates `session.snooze`'s arguments: `until`, `wake` or both, `until` an epoch time.
    static func snoozeRequest(_ args: ControlArgs?) -> Result<SnoozeRequest, ArgumentRejection> {
        var mode: SnoozeWakeMode?
        if let wake = args?.wake {
            guard let parsed = SnoozeWakeMode(rawValue: wake) else {
                return .failure(ArgumentRejection(message: "invalid wake mode: \(wake) (never, while-blocked or on-blocked)"))
            }
            mode = parsed
        }
        guard args?.until != nil || mode != nil else { return .failure(ArgumentRejection(message: "session.snooze requires --until or --wake")) }
        if let until = args?.until, !until.isFinite { return .failure(ArgumentRejection(message: "--until must be an epoch time")) }
        return .success(SnoozeRequest(until: args?.until.map(Date.init(timeIntervalSince1970:)), wake: mode))
    }

    func dispatchSessionSnooze(_ request: ControlRequest) -> ControlResponse {
        switch Self.snoozeRequest(request.args) {
        case .failure(let rejection): ControlResponse(ok: false, error: rejection.message)
        case .success(let snooze): actions.snoozeSession(request.target, window: request.args?.window, until: snooze.until, wake: snooze.wake)
        }
    }
}
