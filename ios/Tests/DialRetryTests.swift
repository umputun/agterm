import Foundation
import NIOCore
import NIOPosix
import Testing
@testable import agterm

@MainActor
struct DialRetryTests {
    private final class Clock {
        var now: TimeInterval = 0
        var dials: [TimeInterval] = []
        var waits = 0
    }

    private func retry(_ clock: Clock) -> DialRetry {
        DialRetry(sleep: { _ in }, now: { clock.now })
    }

    private func unreachable() -> IOError { IOError(errnoCode: EHOSTUNREACH, reason: "connect") }

    @Test func anUnreachableDialIsRetriedUntilItConnects() async throws {
        let clock = Clock()
        let result = try await retry(clock).run(limit: 10, waiting: { clock.waits += 1; clock.now += 1 }, dial: { deadline in
            clock.dials.append(deadline)
            if clock.dials.count < 3 { throw unreachable() }
            return 7
        })
        #expect(result == 7)
        #expect(clock.waits == 2)
        #expect(clock.dials == [10, 10, 10])
    }

    @Test func retriesStopWhenTheBudgetRunsOutAndEachDialGetsOnlyTheTimeLeft() async {
        let clock = Clock()
        await #expect(throws: IOError.self) {
            try await retry(clock).run(limit: 10, waiting: { clock.now += 1 }, dial: { deadline in
                clock.dials.append(deadline)
                clock.now += 0.5
                throw unreachable()
            })
        }
        #expect(clock.dials.first == 10)
        #expect(clock.dials.last.map { $0 > 1 && $0 < 2 } == true)
        #expect(clock.dials.count == 20)
    }

    @Test func aRefusedDialIsNotRetried() async {
        let clock = Clock()
        await #expect(throws: IOError.self) {
            try await retry(clock).run(limit: 10, waiting: { clock.waits += 1 }, dial: { deadline in
                clock.dials.append(deadline)
                throw IOError(errnoCode: ECONNREFUSED, reason: "connect")
            })
        }
        #expect(clock.dials.count == 1)
        #expect(clock.waits == 0)
    }

    @Test func cancellingDuringThePauseEndsTheRetries() async {
        let clock = Clock()
        let retry = retry(clock)
        let attempt = Task {
            try await retry.run(limit: 10, waiting: { withUnsafeCurrentTask { $0?.cancel() } }, dial: { deadline in
                clock.dials.append(deadline)
                throw unreachable()
            })
        }
        await #expect(throws: CancellationError.self) { try await attempt.value }
        #expect(clock.dials.count == 1)
    }

    @Test(arguments: [
        (IOError(errnoCode: EHOSTUNREACH, reason: "connect") as Error, DialFailure?.some(.unreachable)),
        (IOError(errnoCode: ENETUNREACH, reason: "connect"), .unreachable),
        (IOError(errnoCode: ECONNREFUSED, reason: "connect"), .refused),
        (ChannelError.connectTimeout(.seconds(10)), .timedOut),
        (LinkError.timedOut("connect"), .timedOut),
        (LinkError.timedOut("redeem"), nil),
        (LinkError.keyRefused, nil),
        (IOError(errnoCode: EPIPE, reason: "write"), nil),
    ])
    func aFailureIsNamedByWhatStoppedTheDial(error: Error, failure: DialFailure?) {
        #expect(DialFailure(error) == failure)
    }

    @Test(arguments: [([EHOSTUNREACH, ECONNREFUSED], DialFailure.refused), ([ENETUNREACH, ETIMEDOUT], .timedOut),
                      ([ENETUNREACH, EHOSTUNREACH], .unreachable), ([EHOSTUNREACH, EADDRNOTAVAIL], nil), ([], nil)] as [([Int32], DialFailure?)])
    func everyAddressOfADialCountsAndOnlyNoRouteAnywhereIsUnreachable(codes: [Int32], failure: DialFailure?) {
        #expect(DialFailure(codes: codes) == failure)
    }

    @Test func theErrorABootstrapThrowsForAClosedPortReadsAsRefused() async throws {
        let group = MultiThreadedEventLoopGroup.singleton
        let server = try await ServerBootstrap(group: group).bind(host: "127.0.0.1", port: 0).get()
        let port = try #require(server.localAddress?.port)
        try await server.close().get()
        let error = await #expect(throws: NIOConnectionError.self) {
            try await ClientBootstrap(group: group).connect(host: "127.0.0.1", port: port).get()
        }
        #expect(error.map { DialFailure($0) } == .refused)
    }
}
