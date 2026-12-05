import Observation

/// KeyRepeat sends a held key the way a hardware keyboard does: once on touch down, then again after `delay` every
/// `interval` until the finger lifts. The repeat stops for good once `isOpen` turns false, so keys never arrive through
/// input that reopened without a finger down.
@MainActor @Observable
final class KeyRepeat {
    static let delay: Duration = .milliseconds(400)
    static let interval: Duration = .milliseconds(90)

    /// held is the key under the finger, nil once it lifts.
    private(set) var held: PaneKey?
    @ObservationIgnored private let send: (PaneKey) -> Void
    @ObservationIgnored private let isOpen: () -> Bool
    @ObservationIgnored private let pause: (Duration) async throws -> Void
    @ObservationIgnored private(set) var repeating: Task<Void, Never>?

    init(send: @escaping (PaneKey) -> Void, isOpen: @escaping () -> Bool = { true },
         pause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.send = send
        self.isOpen = isOpen
        self.pause = pause
    }

    /// press starts `key`, taking the repeat from any key held before; pressing the key already held does nothing.
    func press(_ key: PaneKey) {
        guard isOpen() else { return stop() }
        guard key != held else { return }
        repeating?.cancel()
        held = key
        send(key)
        repeating = Task { [weak self, pause, send, isOpen] in
            do {
                try await pause(Self.delay)
                while !Task.isCancelled, isOpen() {
                    send(key)
                    try await pause(Self.interval)
                }
            } catch {}
            if !isOpen() { self?.stop() }
        }
    }

    /// release ends the hold `key` started; a key another finger took over since keeps repeating.
    func release(_ key: PaneKey) {
        guard key == held else { return }
        stop()
    }

    func stop() {
        repeating?.cancel()
        held = nil
    }
}
