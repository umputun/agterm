import Foundation

/// MacActivity is what a Mac's display, lock and input say about whether someone is at it, the reading behind the
/// phone's alert deferral and question holds.
public struct MacActivity: Equatable, Sendable {
    /// idleChoices are the Settings ▸ Phones inactivity timer's minutes; any other stored value means no timer.
    public static let idleChoices = [2, 5, 10, 30]

    public var displayAsleep: Bool
    public var screenLocked: Bool
    /// idleSeconds is the time since the last keyboard or mouse input, nil when the system does not report it.
    public var idleSeconds: TimeInterval?

    public init(displayAsleep: Bool, screenLocked: Bool, idleSeconds: TimeInterval?) {
        self.displayAsleep = displayAsleep
        self.screenLocked = screenLocked
        self.idleSeconds = idleSeconds
    }

    /// inUse is an awake, unlocked display, which with `idleMinutes` also needs input within that many minutes.
    public func inUse(idleMinutes: Int?) -> Bool {
        guard !displayAsleep, !screenLocked else { return false }
        guard let idleMinutes, let idleSeconds else { return true }
        return idleSeconds < TimeInterval(idleMinutes * 60)
    }
}
