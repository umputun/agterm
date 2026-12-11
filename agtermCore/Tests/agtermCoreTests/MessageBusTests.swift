import Foundation
import Testing
@testable import agtermCore

@MainActor
struct MessageBusTests {
    private let paneA = UUID()
    private let paneB = UUID()

    private func recipient(_ pane: UUID) -> MessageRecipient {
        MessageRecipient(pane: pane, address: "S:\(pane.uuidString)")
    }

    @discardableResult
    private func send(_ bus: MessageBus, _ body: String, to panes: [UUID]) throws -> MessageSendResult {
        try bus.send(body, from: "S:sender", to: panes.map(recipient), now: 1)
    }

    @Test func aBatchNeverExceedsTheCapAndReadAndAckKeepsTheRest() throws {
        let bus = MessageBus()
        let queued = MessageBus.maxBatch + 8
        for i in 0..<queued { try send(bus, "m\(i)", to: [paneA]) }

        let read = bus.read(pane: paneA, limit: 100)
        #expect(read.messages.map(\.body) == (0..<MessageBus.maxBatch).map { "m\($0)" })
        #expect(read.remaining == 8)

        let taken = bus.readAndAck(pane: paneA, limit: 100)
        #expect(taken == read)
        #expect(bus.read(pane: paneA, limit: 100).messages.map(\.body) == (MessageBus.maxBatch..<queued).map { "m\($0)" })
    }

    @Test func ackIsScopedToTheReadersMailbox() throws {
        let bus = MessageBus()
        let sent = try send(bus, "both", to: [paneA, paneB])

        #expect(bus.ack(pane: paneA, ids: [sent.messageID]) == [sent.messageID])
        #expect(bus.pending(for: paneB) == 1)
    }

    @Test func aFullMailboxRefusesThatRecipientOnly() throws {
        let bus = MessageBus()
        for _ in 0..<MessageBus.maxMessages { try send(bus, "x", to: [paneA]) }

        let result = try send(bus, "late", to: [paneA, paneB])

        #expect(result.rejected == [MessageRejection(address: "S:\(paneA.uuidString)", reason: .mailboxFull)])
        #expect(result.delivered == ["S:\(paneB.uuidString)"])
        #expect(bus.pending(for: paneA) == MessageBus.maxMessages)
        #expect(bus.pending(for: paneB) == 1)
    }

    @Test func disposeEmptiesOnlyThatPane() throws {
        let bus = MessageBus()
        try send(bus, "both", to: [paneA, paneB])

        bus.dispose(pane: paneA)

        #expect(bus.pending(for: paneA) == 0)
        #expect(bus.read(pane: paneA).messages.isEmpty)
        #expect(bus.pending(for: paneB) == 1)
    }
}
