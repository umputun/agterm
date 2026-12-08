import Foundation
import Testing
@testable import agtermCore

struct NavigationHistoryTests {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID(), x = UUID()

    private func history(_ moves: [(to: UUID, from: UUID)]) -> NavigationHistory {
        var history = NavigationHistory()
        for move in moves { history.record(to: move.to, from: move.from) }
        return history
    }

    @Test func recordAppendsOriginAndDestination() {
        let history = history([(b, a)])
        #expect(history.entries == [a, b])
        #expect(history.index == 1)
    }

    @Test func recordWithoutMoveOrOriginIsNoOp() {
        var history = NavigationHistory()
        history.record(to: a, from: nil)
        history.record(to: a, from: a)
        #expect(history.entries.isEmpty)
        #expect(history.index == -1)
    }

    @Test func recordFromCurrentEntryDoesNotDuplicateIt() {
        let history = history([(b, a), (c, b)])
        #expect(history.entries == [a, b, c])
    }

    @Test func recordFromUnrecordedSelectionAppendsIt() {
        let history = history([(b, a), (c, x)])
        #expect(history.entries == [a, b, x, c])
    }

    @Test func recordAfterBackDropsForwardEntries() {
        var history = history([(b, a), (c, b)])
        history.move(to: 0)
        history.record(to: d, from: a)
        #expect(history.entries == [a, d])
        #expect(history.index == 1)
    }

    @Test func recordTrimsFromFrontPastLimit() {
        var history = NavigationHistory()
        let ids = (0...NavigationHistory.limit).map { _ in UUID() }
        for (from, to) in zip(ids, ids.dropFirst()) { history.record(to: to, from: from) }
        #expect(history.entries.count == NavigationHistory.limit)
        #expect(history.entries.first == ids[1])
        #expect(history.index == NavigationHistory.limit - 1)
    }

    @Test func backAndForwardSkipCurrentAndUnreachable() {
        var history = history([(b, a), (c, b), (b, c)])
        let all: Set = [a, b, c]
        #expect(history.backTarget(current: b, valid: all)?.id == c)
        #expect(history.backTarget(current: b, valid: [a, b])?.id == a)
        history.move(to: 0)
        #expect(history.forwardTarget(current: a, valid: all)?.id == b)
        #expect(history.forwardTarget(current: b, valid: all)?.id == c)
        #expect(history.forwardTarget(current: a, valid: [a])?.id == nil)
    }

    @Test func backFromUnrecordedSelectionStartsAtCursor() {
        let history = history([(b, a)])
        #expect(history.backTarget(current: x, valid: [a, b, x])?.id == b)
        #expect(history.backTarget(current: x, valid: [a, b, x])?.position == 1)
    }

    @Test(arguments: [
        (removed: 0, entries: 3, index: 1),
        (removed: 2, entries: 3, index: 1),
        (removed: 3, entries: 3, index: 2),
    ])
    func removeKeepsCursorBetweenSameSurvivors(removed: Int, entries: Int, index: Int) {
        let ids = [a, b, c, d]
        var history = history([(b, a), (c, b), (d, c)])
        history.move(to: 2)
        history.remove([ids[removed]])
        #expect(history.entries.count == entries)
        #expect(history.index == index)
    }

    @Test func removeAtCursorBeforeAllSurvivorsLeavesNoCurrentEntry() {
        var history = history([(b, a), (c, b)])
        history.move(to: 0)
        history.remove([a])
        #expect(history.index == -1)
        #expect(history.backTarget(current: x, valid: [b, c, x]) == nil)
        #expect(history.forwardTarget(current: x, valid: [b, c, x])?.id == b)
    }
}
