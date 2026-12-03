import CoreGraphics
import Observation

/// ArrowPad turns a drag on the key bar's arrow key into arrow keys: past `threshold` points from where the finger
/// went down, the dominant axis picks the arrow, sent once at once and again while the finger stays there. The repeat
/// stops for good once `isOpen` turns false, so arrows never arrive through input that reopened without a finger down.
@MainActor @Observable
final class ArrowPad {
    static let threshold: CGFloat = 14
    static let delay: Duration = .milliseconds(400)
    static let interval: Duration = .milliseconds(90)

    /// direction is the arrow the finger points at now, nil while it rests within the threshold or is lifted.
    private(set) var direction: PaneKey?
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

    static func direction(for translation: CGSize) -> PaneKey? {
        let (dx, dy) = (translation.width, translation.height)
        guard max(abs(dx), abs(dy)) >= threshold else { return nil }
        if abs(dx) >= abs(dy) { return dx < 0 ? .left : .right }
        return dy < 0 ? .up : .down
    }

    func drag(_ translation: CGSize) {
        guard isOpen() else {
            end()
            return
        }
        let next = Self.direction(for: translation)
        guard next != direction else { return }
        repeating?.cancel()
        direction = next
        guard let next else { return }
        send(next)
        repeating = Task { [weak self, pause, send, isOpen] in
            do {
                try await pause(Self.delay)
                while !Task.isCancelled, isOpen() {
                    send(next)
                    try await pause(Self.interval)
                }
            } catch {}
            if !isOpen() { self?.direction = nil }
        }
    }

    func end() {
        repeating?.cancel()
        direction = nil
    }
}
