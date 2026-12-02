import Foundation
import LocalAuthentication
import Testing
@testable import agterm

@MainActor
struct PresenceGateTests {
    private final class Prompts {
        var count = 0
        var declines = false
        var waiting: [CheckedContinuation<Void, Error>] = []
        var clock = Date(timeIntervalSince1970: 1_000_000)

        func answer() {
            let waiting = waiting
            self.waiting = []
            for continuation in waiting {
                if declines { continuation.resume(throwing: LAError(.userCancel)) } else { continuation.resume() }
            }
        }
    }

    private func gate(_ prompts: Prompts) -> PresenceGate {
        PresenceGate(now: { prompts.clock }, evaluate: { _ in
            prompts.count += 1
            try await withCheckedThrowingContinuation { prompts.waiting.append($0) }
        })
    }

    private func granted(_ gate: PresenceGate, _ prompts: Prompts) async throws -> ObjectIdentifier {
        let task = Task { ObjectIdentifier(try await gate.context()) }
        #expect(await eventually { prompts.waiting.count == 1 })
        prompts.answer()
        return try await task.value
    }

    @Test func dialsWaitingTogetherShareOnePromptAndGetAContextThatNeverPromptsAgain() async throws {
        let prompts = Prompts()
        let gate = gate(prompts)

        let first = Task { ObjectIdentifier(try await gate.context()) }
        let second = Task { try await gate.context().interactionNotAllowed }
        #expect(await eventually { prompts.waiting.count == 1 })
        prompts.answer()

        #expect(try await second.value)
        #expect(try await first.value == ObjectIdentifier(try await gate.context()))
        #expect(prompts.count == 1)
    }

    @Test func theAnswerIsKeptForFiveMinutes() async throws {
        let prompts = Prompts()
        let gate = gate(prompts)
        let start = prompts.clock
        let context = try await granted(gate, prompts)

        prompts.clock = start.addingTimeInterval(299)
        #expect(ObjectIdentifier(try await gate.context()) == context)
        prompts.clock = start.addingTimeInterval(301)

        #expect(try await granted(gate, prompts) != context)
        #expect(prompts.count == 2)
    }

    @Test func aDeclinedPromptIsPresenceNeededAndTheNextDialAsksAgain() async throws {
        let prompts = Prompts()
        prompts.declines = true
        let gate = gate(prompts)

        await #expect(throws: LinkError.presenceNeeded) { try await granted(gate, prompts) }
        prompts.declines = false
        _ = try await granted(gate, prompts)

        #expect(prompts.count == 2)
    }

    @Test func aForgottenAnswerIsAskedForAgain() async throws {
        let prompts = Prompts()
        let gate = gate(prompts)
        _ = try await granted(gate, prompts)

        gate.forget()
        _ = try await granted(gate, prompts)

        #expect(prompts.count == 2)
    }
}
