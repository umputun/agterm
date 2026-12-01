import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

@MainActor
struct ServerActionsAskTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func ask(style: ControlAskStyle = .terminal) -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")], style: style)
    }

    @Test func anAskWithNoConnectedMacWaitsUnpresented() throws {
        let session = try newSession()
        let pending = ask()

        let reply = harness.actions.openAsk(pending, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                            follow: false)

        #expect(reply.ok)
        #expect(session.askPending?.id == pending.id)
        #expect(!session.askPresentedRemotely)
        #expect(harness.actions.askResult(pending.id, window: nil).result?.ask?.result == .pending)
        let node = harness.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.interactions == [ControlInteraction(kind: "ask", id: pending.id, state: ControlInteraction.unpresented)])
    }

    private func phone(on session: Session, leading panes: [UUID]) throws -> PhoneSink {
        let sink = PhoneSink()
        let hub = try #require(harness.store.presentationHub)
        let hello = PresentationHello(version: 1, kinds: PresentationHub.phoneKinds, mode: .mirror, device: "iphone")
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let gen = sink.frames[0].gen
        hub.receive(PresentationFrame(gen: gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: panes))), from: id)
        sink.lost = { hub.unsubscribe(id) }
        return sink
    }

    private func openAgent(_ ask: PendingAsk, in session: Session, paneID: String? = nil, token: String? = nil) -> ControlResponse {
        harness.actions.openAgentAsk(ask, target: session.id.uuidString, window: nil,
                                     placement: ControlAskPlacement(paneID: paneID ?? session.paneIdentity.uuidString), token: token)
    }

    @Test func anAgentAskWithNoPhoneIsRefusedAndLeavesTheSlotFree() throws {
        let session = try newSession()

        #expect(openAgent(ask(), in: session) == ControlResponse(ok: false, error: "not presented"))

        #expect(session.askPending == nil)
        let unknown = UUID().uuidString
        #expect(openAgent(ask(), in: session, paneID: unknown).error == "unknown pane id: \(unknown)")
    }

    @Test func anAgentAskReachesThePhoneAndEndsWhenItIsGone() throws {
        let session = try newSession()
        let sink = try phone(on: session, leading: [session.paneIdentity])
        let pending = ask()

        let reply = openAgent(pending, in: session)

        #expect(reply.result?.id == pending.id)
        #expect(reply.result?.token?.isEmpty == false)
        #expect(sink.frames.contains { if case .askRequest(let request) = $0.body { request.id == pending.id } else { false } })
        var ended: ControlAskOutcome?
        let earlier = session.onRemoteAskEnded
        session.onRemoteAskEnded = { [harness] id in
            ended = harness.actions.askResult(id, window: nil).result?.ask?.result
            earlier?(id)
        }
        sink.lost()
        #expect(ended == .cancelled)
        #expect(session.askPending == nil)
    }

    @Test func anAgentAskEndsAtItsDeadline() async throws {
        let session = try newSession()
        _ = try phone(on: session, leading: [session.paneIdentity])
        var timed = ask()
        timed.deadline = Date().addingTimeInterval(0.1)
        try #require(openAgent(timed, in: session).ok)

        let ended = await eventually { session.askPending == nil }

        #expect(ended)
    }

    @Test func anAskNoFrameCanCarryIsRefusedBeforeBooking() throws {
        let session = try newSession()
        let huge = PendingAsk(id: UUID().uuidString, title: "deploy?", message: String(repeating: "x", count: 300 * 1024),
                              buttons: [ControlAskButton(id: "yes", label: "Yes")])

        let reply = harness.actions.openAsk(huge, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                            follow: false)

        #expect(reply == ControlResponse(ok: false, error: "ask is too large to send to a Mac"))
        #expect(session.askPending == nil)
    }

    @Test func aSecondAskWhileOneWaitsIsRefused() throws {
        let session = try newSession()
        _ = harness.actions.openAsk(ask(), target: session.id.uuidString, window: nil, placement: ControlAskPlacement(), follow: false)

        let reply = harness.actions.openAsk(ask(), target: session.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                            follow: false)

        #expect(reply == ControlResponse(ok: false, error: "ask already pending"))
    }

    @Test func aWaitingAskEndsAtItsDeadline() async throws {
        let session = try newSession()
        var timed = ask()
        timed.deadline = Date().addingTimeInterval(0.1)
        let opened = harness.actions.openAsk(timed, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                             follow: false)
        try #require(opened.ok)
        // read at resolution: the registry's retained results are process-wide, and parallel tests can evict this one
        var resolved: (reply: ControlResponse, owner: AskRegistry.Owner?)?
        let earlier = session.onRemoteAskEnded
        session.onRemoteAskEnded = { [harness] id in
            resolved = (harness.actions.askResult(id, window: nil), harness.store.askRegistry.owner(for: id))
            earlier?(id)
        }
        let node = harness.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.interactions?.first?.deadline == timed.deadline?.timeIntervalSince1970)

        let ended = await eventually { resolved != nil }
        #expect(ended, "pending \(String(describing: session.askPending?.id))")
        #expect(resolved?.reply.result?.ask?.result == .cancelled, "\(String(describing: resolved))")
        #expect(session.askPending == nil)
    }

    private final class PhoneSink: PresentationSink {
        var frames: [PresentationFrame] = []
        var lost: () -> Void = {}

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    @Test func aCancelledWaitingAskEnds() throws {
        let session = try newSession()
        let pending = ask()
        _ = harness.actions.openAsk(pending, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(), follow: false)

        #expect(harness.actions.cancelAsk(pending.id, window: nil).ok)

        #expect(harness.actions.askResult(pending.id, window: nil).result?.ask?.result == .cancelled)
    }

    // regression: results other tests retained in the shared registry evicted this server's finished ask
    @Test func aFinishedAskIsRetainedInTheStoresRegistryOnly() throws {
        let session = try newSession()
        let pending = ask()
        _ = harness.actions.openAsk(pending, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(), follow: false)

        #expect(harness.actions.cancelAsk(pending.id, window: nil).ok)

        #expect(harness.store.askRegistry.result(for: pending.id)?.result.result == .cancelled)
        #expect(AskRegistry.shared.result(for: pending.id) == nil)
    }

    @Test func anAskOfAnEarlierRunIsUnknownToANewOne() throws {
        let session = try newSession()
        let pending = ask()
        _ = harness.actions.openAsk(pending, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(), follow: false)
        let restarted = try ServerHarness()

        #expect(restarted.actions.askResult(pending.id, window: nil) == ControlResponse(ok: false, error: "unknown ask: \(pending.id)"))
    }

    @Test func aWindowAskWithNoSessionIsRefused() {
        let reply = harness.actions.openAsk(ask(style: .gui), target: nil, window: nil, placement: ControlAskPlacement(), follow: false)

        #expect(reply == ControlResponse(ok: false, error: "ask.open needs --target on agterm-server, which has no window to show it in"))
    }

    @Test func anAskOnAPaneTheSessionDoesNotHaveIsRefused() throws {
        let session = try newSession()

        let reply = harness.actions.openAsk(ask(), target: session.id.uuidString, window: nil,
                                            placement: ControlAskPlacement(pane: .right), follow: false)

        #expect(reply == ControlResponse(ok: false, error: "session has no split"))
        #expect(session.askPending == nil)
    }

    @Test func anUnknownAskHasNoResultAndCannotBeCancelled() {
        let id = UUID().uuidString

        #expect(harness.actions.askResult(id, window: nil) == ControlResponse(ok: false, error: "unknown ask: \(id)"))
        #expect(harness.actions.cancelAsk(id, window: nil) == ControlResponse(ok: false, error: "unknown ask: \(id)"))
    }
}
