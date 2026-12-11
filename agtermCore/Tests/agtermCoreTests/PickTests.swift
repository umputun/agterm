import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PickTests {
    @Test func anAwaitedPickDeliversTheAnswerOnceAndKeepsItReadable() async throws {
        let controller = PickController()
        let pick = makePick(id: "sessions")
        let outcome = ControlPickResult(result: .picked, id: "one", label: "One", index: 0)

        async let answer = controller.pick(pick)
        try await waitUntil { controller.pending == pick }
        controller.resolve(outcome)
        controller.resolve(ControlPickResult(result: .cancelled))

        #expect(await answer == outcome)
        #expect(controller.result(for: pick.id) == outcome)
        #expect(!controller.modalPending)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        try #require(condition())
    }

    @Test func openRejectsWhileAnotherPickIsPending() {
        let controller = PickController()
        let first = makePick(id: "first")
        let second = makePick(id: "second")

        #expect(controller.open(first))
        #expect(!controller.open(second))
        #expect(controller.pending == first)
        #expect(controller.result(for: "second") == nil)
    }

    @Test func nextOpenKeepsPriorResultReadableForItsOwnPoller() {
        let controller = PickController()
        let first = makePick(id: "first")
        let firstResult = ControlPickResult(result: .custom, query: "typed")
        #expect(controller.open(first))
        controller.resolve(firstResult)

        let second = makePick(id: "second")
        #expect(controller.open(second))

        #expect(controller.result(for: first.id) == firstResult)
        #expect(controller.result(for: second.id) == ControlPickResult(result: .pending))
    }

    @Test func registryUnregisterCancelsAndRetainsResultForItsPollers() {
        let registry = PickRegistry.shared
        let id = UUID()
        let controller = PickController()
        let pick = makePick(id: "closed-window")
        defer { registry.unregister(id) }
        registry.register(id, controller: controller)
        #expect(controller.open(pick))

        registry.unregister(id)

        #expect(registry.controller(for: id) == nil)
        #expect(registry.retainedResult(for: pick.id)?.windowID == id)
        #expect(registry.retainedResult(for: pick.id)?.result == ControlPickResult(result: .cancelled))
    }

    @Test func registryTrimDropsTheOldestAnswerNotTheFirstTransferred() {
        let registry = PickRegistry.shared
        let marker = UUID().uuidString

        // answer the fillers FIRST, so they are the older answers, but leave their windows open.
        let fillers = (0..<PickRegistry.retainedResultLimit).map { index -> (UUID, PickController) in
            let id = UUID()
            let controller = PickController()
            registry.register(id, controller: controller)
            #expect(controller.open(makePick(id: "\(marker)-filler-\(index)")))
            controller.cancel()
            return (id, controller)
        }
        // answer the newest pick AFTER them, and close its window FIRST so it transfers to the front.
        let newestWindow = UUID()
        let newest = PickController()
        registry.register(newestWindow, controller: newest)
        #expect(newest.open(makePick(id: "\(marker)-newest")))
        newest.cancel()
        registry.unregister(newestWindow)

        for (id, _) in fillers { registry.unregister(id) }

        #expect(registry.retainedResult(for: "\(marker)-newest") != nil,
                "trimming must not drop the newest answer just because its window closed first")
        #expect(registry.retainedResult(for: "\(marker)-filler-0") == nil,
                "the oldest answer is the one that goes")
    }

    private func makePick(id: String) -> PendingPick {
        PendingPick(
            id: id,
            items: [ControlPickItem(id: "one", label: "One")],
            prompt: "Choose",
            allowCustom: true
        )
    }
}
