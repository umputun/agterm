import Foundation

/// How session processes are restored after an app restart.
public enum RestoreMode: String, Codable, CaseIterable, Sendable {
    case none
    case rerun
    case live

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = RestoreMode(rawValue: raw) ?? .none
    }

    public var displayName: String {
        switch self {
        case .none: "Fresh shells"
        case .rerun: "Re-run commands"
        case .live: "Live sessions"
        }
    }

    public func launchDecision(liveUnavailableReason: String?, modeKnown: Bool = true) -> RestoreLaunchDecision {
        let active: RestoreMode = self == .live && liveUnavailableReason != nil ? .none : self
        return RestoreLaunchDecision(requested: self, active: active,
                                     liveUnavailableReason: liveUnavailableReason, modeKnown: modeKnown)
    }
}

public struct RestoreLaunchDecision: Equatable, Sendable {
    public let requested: RestoreMode
    public let active: RestoreMode
    public let liveUnavailableReason: String?
    /// modeKnown is false when `requested` stands in for a mode the settings file could not give, so nothing
    /// may be ended on its account.
    public let modeKnown: Bool

    public init(requested: RestoreMode, active: RestoreMode, liveUnavailableReason: String?, modeKnown: Bool = true) {
        self.requested = requested
        self.active = active
        self.liveUnavailableReason = liveUnavailableReason
        self.modeKnown = modeKnown
    }
}
