import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherMessagesTests {
    private let paneA = UUID()
    private let paneB = UUID()
    private var addressA: String { "S1:\(paneA.uuidString)" }
    private var addressB: String { "S2:\(paneB.uuidString)" }
    private var recipientA: MessageRecipient { MessageRecipient(pane: paneA, address: addressA) }
    private var recipientB: MessageRecipient { MessageRecipient(pane: paneB, address: addressB) }

    private func actions() -> MockControlActions {
        let actions = MockControlActions()
        actions.messagePanes = [
            MessageAddress(session: "s1", pane: .role(.left)): recipientA,
            MessageAddress(session: "S1", pane: .id(paneA)): recipientA,
            MessageAddress(session: "S2", pane: .id(paneB)): recipientB,
        ]
        actions.broadcastPanes = [recipientA, recipientB]
        return actions
    }

    private func dispatch(_ cmd: Command, _ args: ControlArgs, actions: MockControlActions, bus: MessageBus) async -> ControlResponse? {
        await ControlDispatcher(actions: actions, bus: bus).dispatch(ControlRequest(cmd: cmd, args: args))
    }

    @Test func sendDeliversOncePerResolvedPaneAndRejectsTheUnresolved() async throws {
        let (actions, bus) = (actions(), MessageBus())

        let response = await dispatch(.msgSend, ControlArgs(body: "hi", recipients: ["s1:left", addressA, "s9:right"]),
                                      actions: actions, bus: bus)

        let result = try #require(response?.result)
        #expect(response?.ok == true)
        #expect(result.delivered == [addressA])
        #expect(result.rejected == [MessageRejection(address: "s9:right", reason: .unknownPane)])
        let id = try #require(result.messageID)
        #expect(bus.read(pane: paneA).messages.map(\.id.uuidString) == [id])
        #expect(bus.read(pane: paneA).messages.first?.from == nil)
        #expect(actions.queuedMessages == [MockControlActions.Queued(id: id, from: nil, recipients: [recipientA])])
    }

    @Test(arguments: [Command.msgSend, .msgRead, .msgAck])
    func anIdentityTheHostRefusesFailsTheCommand(cmd: Command) async {
        let (actions, bus) = (actions(), MessageBus())
        let stranger = "S1:\(UUID().uuidString)"

        let response = await dispatch(cmd, ControlArgs(body: "hi", all: true, identity: stranger, ids: [UUID().uuidString]),
                                      actions: actions, bus: bus)

        #expect(response?.ok == false)
        #expect(response?.error == "pane not found: \(stranger)")
        #expect(bus.pending(for: paneB) == 0)
    }

    @Test func readWithAckRemovesTheBatchAndNamesIt() async throws {
        let bus = MessageBus()
        let sent = try bus.send("one", from: nil, to: [recipientA], now: 1)

        let response = await dispatch(.msgRead, ControlArgs(identity: addressA, ack: true), actions: actions(), bus: bus)
        let empty = await dispatch(.msgRead, ControlArgs(identity: addressA, ack: true), actions: actions(), bus: bus)

        #expect(response?.result?.acked == [sent.messageID.uuidString])
        #expect(bus.pending(for: paneA) == 0)
        #expect(empty?.result?.acked == [])
        #expect(empty?.result?.messages == [])
    }
}
