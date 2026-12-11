import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsMessagesTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() async throws -> Session {
        try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew)))
    }

    private func address(_ session: Session, _ pane: UUID) -> String { "\(session.id.uuidString):\(pane.uuidString)" }

    private func send(_ body: String, to recipients: [String], as identity: String? = nil) async -> ControlResponse {
        await harness.actions.serve(ControlRequest(cmd: .msgSend, args: ControlArgs(body: body, recipients: recipients, identity: identity)))
    }

    private func read(as identity: String, ack: Bool = false) async -> ControlResponse {
        await harness.actions.serve(ControlRequest(cmd: .msgRead, args: ControlArgs(identity: identity, ack: ack ? true : nil)))
    }

    private func ack(_ ids: [String], as identity: String) async -> ControlResponse {
        await harness.actions.serve(ControlRequest(cmd: .msgAck, args: ControlArgs(identity: identity, ids: ids)))
    }

    private func bodies(_ reply: ControlResponse) -> [String] { reply.result?.messages?.map(\.body) ?? [] }

    @Test func aSwapKeepsTheMailWithThePaneIdentity() async throws {
        let session = try await newSession()
        _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on")
        let split = try #require(session.splitPaneIdentity)
        _ = await send("for the split", to: [address(session, split)])

        #expect(await harness.actions.swapSessionPanes(session.id.uuidString, window: nil).ok)

        #expect(session.paneIdentity == split)
        let left = await send("now left", to: ["\(session.id.uuidString):left"])
        #expect(left.result?.delivered == [address(session, split)])
        #expect(bodies(await read(as: address(session, split), ack: true)) == ["for the split", "now left"])
    }

    @Test(arguments: [Command.msgSend, .msgRead, .msgAck])
    func anIdentityThatIsNotALivePaneIsRefused(_ cmd: Command) async throws {
        let session = try await newSession()
        let stranger = address(session, UUID())

        let reply = await harness.actions.serve(ControlRequest(cmd: cmd, args: ControlArgs(body: "x", all: true, identity: stranger,
                                                                                           ids: [UUID().uuidString])))

        #expect(!reply.ok)
        #expect(reply.error?.contains("is not a live pane of session") == true)
    }

    private final class FrameSink: PresentationSink {
        var messages: [PresentationMessage] = []
        var mail: PresentationMail?
        func offer(_ frame: PresentationFrame) -> Bool {
            switch frame.body {
            case .message(let message): messages.append(message)
            case .snapshot(let snapshot): mail = snapshot.mail
            case .mail(let mail): self.mail = mail
            default: break
            }
            return true
        }
        func close(_: PresentationHub.CloseReason) {}
    }

    private func subscribe(_ session: Session, mode: PresentationMode = .mirror) throws -> FrameSink {
        let sink = FrameSink()
        let hub = try #require(harness.store.presentationHub)
        _ = try hub.subscribe(session: session.id, hello: PresentationHello(version: PresentationCodec.version,
                                                                            kinds: PresentationHub.supportedKinds, mode: mode),
                              sink: sink) { harness.store.presentationSnapshot(forSession: session.id) }
        return sink
    }

    private func deliver(_ count: Int, to pane: UUID) throws {
        for _ in 0..<count { _ = try MessageBus.shared.send("m", from: nil, to: [MessageRecipient(pane: pane, address: "S:\(pane)")], now: 1) }
    }

    @Test func closingASplitOrThePrimaryKeepsTheSurvivorsMail() async throws {
        let first = try await newSession()
        _ = harness.actions.splitSession(first.id.uuidString, window: nil, mode: "on")
        let (main, split) = (first.paneIdentity, try #require(first.splitPaneIdentity))
        try deliver(1, to: main)
        try deliver(1, to: split)

        _ = await harness.actions.serve(ControlRequest(cmd: .sessionSplitClose, target: first.id.uuidString))

        #expect([main, split].map(MessageBus.shared.pending(for:)) == [1, 0])
        MessageBus.shared.dispose(pane: main)

        let second = try await newSession()
        _ = harness.actions.splitSession(second.id.uuidString, window: nil, mode: "on")
        let (primary, survivor) = (second.paneIdentity, try #require(second.splitPaneIdentity))
        try deliver(1, to: primary)
        try deliver(1, to: survivor)

        #expect(harness.store.closePrimaryPane(second.id) == .promoted)

        #expect(second.paneIdentity == survivor)
        #expect([primary, survivor].map(MessageBus.shared.pending(for:)) == [0, 1])
        MessageBus.shared.dispose(pane: survivor)
    }
}
