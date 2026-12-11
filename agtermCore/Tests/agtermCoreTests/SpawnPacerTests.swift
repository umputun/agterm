import Foundation
import Testing
@testable import agtermCore

@MainActor
struct SpawnPacerTests {
    private let interval = Duration.milliseconds(100)

    @Test func discardingAnExpectedKeyThatNeverRequestsDoesNotBlockDrain() {
        let clock = FakeSpawnClock()
        let log = GrantLog()
        let pacer = makePacer(clock: clock, log: log)
        let unmounted = UUID(), queued = UUID()
        pacer.arm(order: [unmounted, queued], burst: [])
        #expect(!pacer.request(queued))
        #expect(!clock.hasPendingWake)

        pacer.discard(unmounted)
        clock.drain()
        #expect(log.keys == [queued])
        #expect(pacer.isPassthrough)
    }

    @Test func burstGrantReleasesAFollowerThatRequestedFirst() throws {
        let clock = FakeSpawnClock()
        let log = GrantLog()
        let pacer = makePacer(clock: clock, log: log)
        let visible = UUID(), later = UUID()
        pacer.arm(order: [visible, later], burst: [visible])
        #expect(!pacer.request(later))
        #expect(!clock.hasPendingWake)

        clock.advance(interval * 5)
        #expect(pacer.request(visible))
        #expect(log.keys == [visible])

        clock.advance(interval / 2)
        clock.firePendingWake()
        #expect(log.keys == [visible])

        clock.fireNextWake()
        try #require(log.keys == [visible, later])
        #expect(log.instants[1] - log.instants[0] == interval)
        #expect(pacer.isPassthrough)
    }

    private func makePacer(clock: FakeSpawnClock, log: GrantLog) -> SpawnPacer {
        let pacer = SpawnPacer(interval: interval, now: { clock.now }, schedule: { clock.schedule($0, $1) })
        pacer.onGrant = { key in log.record(key, at: clock.now) }
        return pacer
    }
}

@MainActor
private final class FakeSpawnClock {
    private(set) var now = ContinuousClock().now
    private var pending: (deadline: ContinuousClock.Instant, body: @MainActor () -> Void)?

    var hasPendingWake: Bool { pending != nil }

    func schedule(_ delay: Duration, _ body: @escaping @MainActor () -> Void) {
        pending = (now + delay, body)
    }

    func advance(_ amount: Duration) { now += amount }

    /// Runs the pending wake where the clock stands, so a test can wake the pacer late or early.
    @discardableResult func firePendingWake() -> Bool {
        guard let wake = pending else { return false }
        pending = nil
        wake.body()
        return true
    }

    @discardableResult func fireNextWake() -> Bool {
        guard let wake = pending else { return false }
        if wake.deadline > now { now = wake.deadline }
        return firePendingWake()
    }

    func drain(limit: Int = 20) {
        for _ in 0..<limit where hasPendingWake { fireNextWake() }
    }
}

@MainActor
private final class GrantLog {
    private(set) var keys: [UUID] = []
    private(set) var instants: [ContinuousClock.Instant] = []

    func record(_ key: UUID, at instant: ContinuousClock.Instant) {
        keys.append(key)
        instants.append(instant)
    }
}
