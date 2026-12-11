import Foundation
import Testing
@testable import agtermCore

@MainActor
struct OverlayJobsTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_789_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    nonisolated static let context = OverlayLaunchContext(command: "revdiff", cwd: "/work", sessionEnvironment: [:])

    let clock = Clock()

    func makeJobs() -> (OverlayJobs, () -> [OverlayJob]) {
        let clock = clock
        let jobs = OverlayJobs(now: { clock.now })
        var finished: [OverlayJob] = []
        jobs.onFinished = { finished.append($0) }
        return (jobs, { finished })
    }

    func register(_ jobs: OverlayJobs) -> String {
        jobs.register(session: UUID(), pane: nil, owner: 1, context: Self.context)
    }

    @Test func aTokenedOfferNeedsItsTokenAndAnUntokenedOneTakesAnIdOnlyClaim() {
        let (jobs, _) = makeJobs()
        let tokened = jobs.register(session: UUID(), pane: nil, owner: 1, context: Self.context, token: "t1")
        let legacy = jobs.register(session: UUID(), pane: nil, owner: 1, context: Self.context)

        #expect(jobs.claim(tokened) {} == nil)
        #expect(jobs.claim(tokened, token: "t2") {} == nil)
        #expect(jobs.claim(tokened, token: "t1") {} == Self.context)
        #expect(jobs.claim(legacy) {} == Self.context)
    }

    @Test func aClaimBeforeTheDeadlineGetsTheContextOnce() {
        let (jobs, _) = makeJobs()
        let id = register(jobs)

        #expect(jobs.claim(id) {} == Self.context)
        #expect(jobs.claim(id) {} == nil)
    }

    @Test func aDeadlineThatWonFailsTheLaunchAndALateClaimSpawnsNothing() {
        let (jobs, finished) = makeJobs()
        let id = register(jobs)

        clock.advance(OverlayJobs.launchWindow)
        jobs.expire()

        #expect(jobs.job(id)?.state == .finished(.launchFailed))
        #expect(jobs.claim(id) {} == nil)
        #expect(finished().map(\.id) == [id])
    }

    @Test func aHelperGoingAwayWithoutAReportEndsUnknown() {
        let (jobs, _) = makeJobs()
        let id = register(jobs)
        _ = jobs.claim(id) {}
        jobs.started(id)

        jobs.helperGone(id)

        #expect(jobs.job(id)?.state == .finished(.unknown))
    }

    @Test func aRunningJobOutlivesEveryTimeout() {
        let (jobs, _) = makeJobs()
        let id = register(jobs)
        _ = jobs.claim(id) {}
        jobs.started(id)

        clock.advance(24 * 3600)
        jobs.expire()

        #expect(jobs.job(id)?.state == .running)
    }

    @Test func onlyTheFirstTerminalOutcomeCounts() {
        let (jobs, finished) = makeJobs()
        let id = register(jobs)
        _ = jobs.claim(id) {}
        jobs.started(id)

        #expect(jobs.finish(id, .exited(3)))
        #expect(!jobs.finish(id, .exited(0)))
        jobs.helperGone(id)

        #expect(jobs.job(id)?.state == .finished(.exited(3)))
        #expect(finished().count == 1)
    }

    @Test func cancellingAClaimedJobReachesItsHelperAndWaitsForItsReport() {
        let (jobs, _) = makeJobs()
        let id = register(jobs)
        var reached = 0
        _ = jobs.claim(id) { reached += 1 }

        #expect(jobs.cancel(id))

        #expect(reached == 1)
        #expect(jobs.job(id)?.state == .claimed(deadline: clock.now.addingTimeInterval(OverlayJobs.startWindow)))
    }
}
