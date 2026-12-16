import Foundation
import Observation
import Testing
@testable import agtermCore

@MainActor
struct RemotePresentationStateTests {
    static let remoteLeft = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    static let remoteRight = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!

    private func attached(version: Int? = 1, split: Bool = true, store: AppStore? = nil) throws -> (AppStore, Session) {
        let store = store ?? makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/tmp", remoteHost: "buildbox"))
        if split { store.toggleSplit(session.id) }
        var daemons = [session.paneIdentity: ZmxSupport.daemonName(for: Self.remoteLeft)]
        if let local = session.splitPaneIdentity { daemons[local] = ZmxSupport.daemonName(for: Self.remoteRight) }
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: daemons,
                                       presentationVersion: version), forSession: session.id)
        return (store, session)
    }

    private func status(_ status: AgentStatus, pane: PresentationPane?) -> PresentationStatus {
        PresentationStatus(status: status, blink: true, color: "#ff8800", shape: .star, pane: pane, changedAt: nil)
    }

    @Test func losingTheStreamClearsTheMirroredStatus() throws {
        let (store, session) = try attached()
        store.setRemoteConnection(.connected, forSession: session.id)
        store.applyRemoteStatus(status(.blocked, pane: nil), forSession: session.id)

        store.setRemoteConnection(.failed("connection reset"), forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
        #expect(session.remotePresentation?.connection == .failed("connection reset"))
    }

    nonisolated static let refusal = "sign_and_send_pubkey: signing failed for ED25519 \"secretive\" from agent: agent refused operation"
    nonisolated static let denied = "me@buildbox: Permission denied (publickey)."

    @Test(arguments: [(255, [refusal, denied], true), (255, [refusal], false), (255, [denied], false), (1, [refusal, denied], false)])
    func onlyALoginFailedByAnAgentRefusalPausesTheStream(status: Int32, stderr: [String], refused: Bool) {
        #expect(RemotePresentationConnection.refusedByAgent(exitStatus: status, stderr: stderr) == refused)
    }

    @Test func aPageChannelWriteKeepsTheStreamPauseAndItsNotice() throws {
        let (store, session) = try attached()
        store.setRemoteStreamPaused(true, forSession: session.id)

        store.setRemoteConnection(.connected, forSession: session.id)

        #expect(session.remoteStreamPaused)
        #expect(session.remoteRowNotice != nil)
        #expect(store.presentationNode(of: session)?.paused == true)
    }

    private func handedOver(pane: PresentationPane? = nil) -> PresentationAsk {
        PresentationAsk(PendingAsk(id: UUID().uuidString, title: "deploy?",
                                   buttons: [ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No")]),
                        pane: pane, owner: 4)
    }

    @Test func aHandedOverAskIsShownOverTheMappedPaneAsAReplica() throws {
        let (store, session) = try attached()
        let ask = handedOver(pane: .identity(Self.remoteRight))

        #expect(store.presentReplicaAsk(ask, forSession: session.id) { _ in })

        #expect(session.askPending?.id == ask.id)
        #expect(session.askPaneIdentity == session.splitPaneIdentity)
        #expect(session.askReplica)
        #expect(store.controlTree().workspaces[0].sessions[0].ask == ControlSessionAsk(id: ask.id, pane: "right", replica: true))
    }

    @Test func aChoiceReplicaSendsTheSelectionAndItsCancelButtonSendsNoButton() throws {
        let (store, session) = try attached()
        let buttons = [ControlAskButton(id: "ok", label: "OK"), ControlAskButton(id: "cancel", label: "Cancel")]
        let form = AskForm.choices(AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")],
                                                 multiple: true))
        for (button, expected) in [(0, PresentationAskAnswer(id: "", owner: 4, button: "ok", selected: ["b"])),
                                   (1, PresentationAskAnswer(id: "", owner: 4, button: nil))] {
            let ask = PresentationAsk(PendingAsk(id: UUID().uuidString, title: "pick", buttons: buttons, form: form, cancelID: "cancel"),
                                      pane: nil, owner: 4)
            var sent: [PresentationFrame.Body] = []
            #expect(store.presentReplicaAsk(ask, forSession: session.id) { sent.append($0) })
            session.updateAskDraft(id: ask.id) { $0.toggle(at: 1) }
            session.answerAsk(id: ask.id, buttonAt: button)
            var answer = expected
            answer.id = ask.id
            #expect(sent == [.askResolve(answer)])
        }
    }

    @Test func losingTheStreamTakesTheReplicaDownWithoutAnswering() throws {
        let (store, session) = try attached()
        store.setRemoteConnection(.connected, forSession: session.id)
        let ask = handedOver()
        var sent: [PresentationFrame.Body] = []
        #expect(store.presentReplicaAsk(ask, forSession: session.id) { sent.append($0) })

        store.setRemoteConnection(.failed("exit 255"), forSession: session.id)

        #expect(session.askPending == nil)
        #expect(sent.isEmpty)
    }

    static let runJob = "ssh -tt buildbox run-job j1"

    private func overlay(pane: PresentationPane? = nil, size: Int? = nil, points: OverlayPointSize = OverlayPointSize(),
                         wait: Bool = false, follow: Bool = false) -> PresentationOverlay {
        PresentationOverlay(job: "j1", pane: pane, sizePercent: size, points: points, backgroundColor: "#102030", follow: follow,
                            wait: wait)
    }

    private final class Closed { var jobs: [String] = [] }

    @discardableResult
    private func show(_ overlay: PresentationOverlay, in store: AppStore, _ session: Session, closed: Closed = Closed()) -> Bool {
        store.presentReplicaOverlay(overlay, command: Self.runJob, forSession: session.id) { closed.jobs.append($0) }
    }

    @Test func aPaneOverlayCoversTheMappedPaneOnly() throws {
        let (store, session) = try attached()

        #expect(show(overlay(pane: .identity(Self.remoteRight)), in: store, session))

        #expect(session.paneOverlay(.right)?.command == Self.runJob)
        #expect(session.paneOverlay(.right)?.replica?.job == "j1")
        #expect(!session.overlayActive)
        let node = store.controlTree().workspaces[0].sessions[0]
        #expect(!node.overlay)
        #expect(node.paneOverlays == ["right"])
    }

    @Test func aPaneOverlayClosedHereOrWithItsPaneTellsTheOrigin() throws {
        let (store, session) = try attached()
        let closed = Closed()
        show(overlay(pane: .identity(Self.remoteRight)), in: store, session, closed: closed)
        store.closePaneOverlay(session.id, pane: .right)
        show(overlay(pane: .identity(Self.remoteRight)), in: store, session, closed: closed)

        store.closeSplit(session.id)

        #expect(closed.jobs == ["j1", "j1"])
    }

    @Test(arguments: [false, true])
    func aRunningOverlayOutlivesTheStreamAndClosesWhenItsJobEnds(_ reconnected: Bool) throws {
        let (store, session) = try attached()
        store.setRemoteConnection(.connected, forSession: session.id)
        show(overlay(pane: .identity(Self.remoteRight), wait: true), in: store, session)

        store.setRemoteConnection(.failed("exit 255"), forSession: session.id)
        #expect(session.paneOverlay(.right) != nil)
        if reconnected { store.setRemoteConnection(.connected, forSession: session.id) }
        store.replicaOverlayHeld(forSession: session.id, pane: .right)

        #expect(session.paneOverlay(.right) == nil)
    }

    // a key in the other pane spent the once-per-status allowance and the owner's first key never reached the origin
    @Test func typingInTheOtherPaneLeavesTheOwnersFirstKeyToTheOrigin() throws {
        let (viewer, session) = try attached()
        let origin = makeStore()
        let ws = origin.addWorkspace(name: "work")
        let originSession = try #require(origin.addSession(toWorkspace: ws.id, cwd: "/repo"))
        origin.toggleSplit(originSession.id)
        origin.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .left), forSession: originSession.id)
        session.remotePresentation?.mode = .presenter
        viewer.onOriginFrame = { _, body in
            guard case .statusClear(var clear) = body else { return false }
            if clear.pane == .identity(Self.remoteLeft) { clear.pane = .identity(originSession.paneIdentity) }
            if clear.pane == .identity(Self.remoteRight) { clear.pane = originSession.splitPaneIdentity.map { .identity($0) } }
            origin.applyPresenterClear(clear, forSession: originSession.id, reset: .firstKey)
            return true
        }
        viewer.applyRemoteStatus(status(.blocked, pane: .identity(Self.remoteLeft)), forSession: session.id)

        #expect(!viewer.forwardStatusKeystroke(.other, pane: .right, forSession: session.id))
        #expect(originSession.agentIndicator.status == .blocked)
        #expect(viewer.forwardStatusKeystroke(.other, pane: .left, forSession: session.id))
        #expect(originSession.agentIndicator.status == .idle)
    }
}
