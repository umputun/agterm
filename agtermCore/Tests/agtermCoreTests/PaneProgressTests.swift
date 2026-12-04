import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PaneProgressTests {
    private let session = UUID()
    private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1000 + seconds) }

    @Test(arguments: [
        (0, 50, ProgressReport.remove),
        (1, 42, .update(PaneProgress(state: .set, percent: 42))),
        (1, -1, .update(PaneProgress(state: .set, percent: 0))),
        (1, 120, .update(PaneProgress(state: .set, percent: 100))),
        (2, -1, .update(PaneProgress(state: .error, percent: nil))),
        (2, 58, .update(PaneProgress(state: .error, percent: 58))),
        (3, 30, .update(PaneProgress(state: .indeterminate, percent: nil))),
        (4, -1, .update(PaneProgress(state: .pause, percent: nil))),
        (4, 30, .update(PaneProgress(state: .pause, percent: 30))),
    ])
    func reportMapsLibghosttyValues(state: Int, progress: Int, expected: ProgressReport) {
        #expect(ProgressReport(state: state, progress: progress) == expected)
    }

    @Test func reportRejectsAnUnknownState() {
        #expect(ProgressReport(state: 9, progress: 10) == nil)
    }

    @Test(arguments: [
        (nil, .set, .started),
        (nil, .indeterminate, .started),
        (nil, .pause, .paused),
        (nil, .error, .error),
        (.set, .indeterminate, nil),
        (.indeterminate, .set, nil),
        (.set, .set, nil),
        (.set, .pause, .paused),
        (.set, .error, .error),
        (.pause, .set, .resumed),
        (.error, .indeterminate, .resumed),
        (.error, .pause, .paused),
        (.pause, .error, .error),
        (.pause, .pause, nil),
        (.error, .error, nil),
    ] as [(ProgressState?, ProgressState, ProgressTransition?)])
    func transitionFollowsStateChanges(old: ProgressState?, new: ProgressState, expected: ProgressTransition?) {
        #expect(ProgressTransition.between(old, new) == expected)
    }

    @Test func firstReportPublishesAtOnce() {
        let book = ProgressBook()
        let transition = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0))
        #expect(transition == .started)
        #expect(book.published["a"] == PaneProgress(state: .set, percent: 10))
    }

    @Test func percentWithinIntervalQueuesAndFlushesLatest() {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 20), token: "a", session: session, pane: .primary, now: at(0.02))
        _ = book.report(PaneProgress(state: .set, percent: 30), token: "a", session: session, pane: .primary, now: at(0.05))
        #expect(book.published["a"]?.percent == 10)
        #expect(book.nextWake == at(0.1))

        _ = book.tick(now: at(0.1))
        #expect(book.published["a"]?.percent == 30)
    }

    @Test func percentAfterIntervalPublishesAtOnce() {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0))
        let transition = book.report(PaneProgress(state: .set, percent: 20), token: "a", session: session, pane: .primary, now: at(1))
        #expect(transition == nil)
        #expect(book.published["a"]?.percent == 20)
        #expect(book.nextWake == at(16))
    }

    @Test(arguments: [
        PaneProgress(state: .pause, percent: 60),
        PaneProgress(state: .indeterminate, percent: nil),
    ])
    func stateChangeDropsTheQueuedPercent(newer: PaneProgress) {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 20), token: "a", session: session, pane: .primary, now: at(0.02))
        _ = book.report(newer, token: "a", session: session, pane: .primary, now: at(0.05))
        #expect(book.published["a"] == newer)

        _ = book.tick(now: at(0.2))
        #expect(book.published["a"] == newer)
    }

    @Test func percentEqualToPublishedDropsTheQueuedValue() {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 20), token: "a", session: session, pane: .primary, now: at(0.02))
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0.05))

        _ = book.tick(now: at(0.2))
        #expect(book.published["a"]?.percent == 10)
    }

    @Test func repeatedReportExtendsTheDeadline() {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(10))

        #expect(book.tick(now: at(15)).isEmpty)
        #expect(book.published["a"] != nil)
        #expect(book.tick(now: at(25)).map(\.token) == ["a"])
        #expect(book.published["a"] == nil)
        #expect(book.nextWake == nil)
    }

    @Test func aGivenLifetimeSetsTheDeadline() {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .primary, now: at(0), lifetime: 4)

        #expect(book.nextWake == at(4))
        #expect(book.tick(now: at(3)).isEmpty)
        #expect(book.tick(now: at(4)).map(\.token) == ["a"])
    }

    @Test func removeDropsPublishedAndQueued() {
        let book = ProgressBook()
        _ = book.report(PaneProgress(state: .set, percent: 10), token: "a", session: session, pane: .split, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 20), token: "a", session: session, pane: .split, now: at(0.02))

        let removed = book.remove("a")
        #expect(removed?.pane == .split)
        #expect(book.published["a"] == nil)
        #expect(book.nextWake == nil)
        #expect(book.remove("a") == nil)
    }

    @Test func tokensListOnlyTheSessionsOwn() {
        let book = ProgressBook()
        let other = UUID()
        _ = book.report(PaneProgress(state: .set, percent: 1), token: "a", session: session, pane: .primary, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 1), token: "b", session: session, pane: .split, now: at(0))
        _ = book.report(PaneProgress(state: .set, percent: 1), token: "c", session: other, pane: .primary, now: at(0))
        #expect(book.tokens(of: session).sorted() == ["a", "b"])
    }
}
