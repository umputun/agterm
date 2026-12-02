import Testing
@testable import agterm

@MainActor
struct ChannelBudgetTests {
    @Test(arguments: [(ChannelKind.catalog, 5), (.presentation, 1), (.attach, 1), (.oneShot, 2)])
    func aStreamPastItsShareIsRefused(kind: ChannelKind, share: Int) {
        let budget = ChannelBudget()
        for _ in 0..<share { #expect(budget.take(kind)) }
        #expect(!budget.take(kind))

        budget.release(kind)
        #expect(budget.take(kind))
    }

    @Test func oneShotsPastTheirSlotsGetOneInTheOrderTheyAsked() async {
        let budget = ChannelBudget()
        #expect(budget.take(.oneShot))
        #expect(budget.take(.oneShot))
        var order: [String] = []
        let first = Task { if await budget.queueOneShot() { order.append("first") } }
        await Task.yield()
        let second = Task { if await budget.queueOneShot() { order.append("second") } }
        await Task.yield()

        budget.release(.oneShot)
        await first.value
        budget.release(.oneShot)
        await second.value

        #expect(order == ["first", "second"])
        #expect(!budget.take(.oneShot))
    }

    @Test func aCancelledOneShotGivesUpItsPlaceInTheQueue() async {
        let budget = ChannelBudget()
        #expect(budget.take(.oneShot))
        #expect(budget.take(.oneShot))
        let cancelled = Task { await budget.queueOneShot() }
        await Task.yield()
        let waiting = Task { await budget.queueOneShot() }
        await Task.yield()

        cancelled.cancel()
        #expect(await cancelled.value == false)
        budget.release(.oneShot)

        #expect(await waiting.value)
    }

    @Test func aClosedBudgetWakesQueuedOneShotsEmptyHandedAndRefusesMore() async {
        let budget = ChannelBudget()
        #expect(budget.take(.oneShot))
        #expect(budget.take(.oneShot))
        let waiting = Task { await budget.queueOneShot() }
        await Task.yield()

        budget.close()

        #expect(await waiting.value == false)
        #expect(!budget.take(.catalog))
        #expect(await budget.queueOneShot() == false)
    }
}
