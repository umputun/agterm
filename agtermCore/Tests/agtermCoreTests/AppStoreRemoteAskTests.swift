import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreRemoteAskTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }
    }

    static let buttons = [ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No")]
    static let window = UUID()

    let store = makeStore()
    let hub = PresentationHub(staleTimeout: 30)
    let presenter = Sink()
    let mirror = Sink()

    private func origin(presented: Bool = true, split: Bool = false,
                        kinds: [String] = []) throws -> (Session, PresentationHub.SubscriberID?) {
        store.presentationHub = hub
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        if split { store.toggleSplit(session.id) }
        setLead(.follower, pane: session.paneIdentity)
        if let pane = session.splitPaneIdentity { setLead(.follower, pane: pane) }
        guard presented else { return (session, nil) }
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: presenter) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        try hub.subscribe(session: session.id, hello: hello, sink: mirror) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return (session, id)
    }

    private func ask(style: ControlAskStyle = .terminal) -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: Self.buttons, style: style)
    }

    private func owner(of session: Session) -> Int { hub.presenter(of: session.id) ?? -1 }

    @Test(arguments: [true, false])
    func anAskGoesToThePrimaryPanesClaimantElseTheHolder(claimed: Bool) throws {
        let (session, _) = try origin(split: true)
        let claimant = Sink()
        let id = try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind],
                                                                                 mode: .presenter), sink: claimant) { PresentationSnapshot(status: nil, hud: nil) }
        let leads = claimed ? [session.paneIdentity] : [try #require(session.splitPaneIdentity)]
        hub.receive(PresentationFrame(gen: claimant.frames[0].gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: leads))), from: id)

        #expect(store.presentAskRemotely(ask(), in: session, paneIdentity: nil, window: Self.window) == true)

        let asked = { (sink: Sink) in sink.bodies.contains { if case .askRequest = $0 { true } else { false } } }
        #expect(asked(claimant) == claimed)
        #expect(asked(presenter) == !claimed)
    }

    private func setLead(_ role: ZmxLeadRole?, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let role, let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: pane)
        }
    }

    @Test(arguments: [AskForm.input(AskInputForm(mode: .line)), .choices(AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A")])), nil])
    func aFormOrCancelRoleAskStaysHereForAPresenterWithoutTheCapability(form: AskForm?) throws {
        let (session, _) = try origin()
        let pending = PendingAsk(id: UUID().uuidString, title: "t", buttons: Self.buttons, form: form, cancelID: "no")

        #expect(store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: Self.window) == nil)
        #expect(session.askPending == nil)
        #expect(!presenter.bodies.contains { if case .askRequest = $0 { true } else { false } })
    }

    @Test(arguments: [
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), "yes", nil, ["a"]),
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), "yes", nil, nil),
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), "yes", String(repeating: "x", count: AskInputForm.maxTextBytes + 1), nil),
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), "yes", "a\u{1}b", nil),
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), "yes", "a\tb", nil),
        RemoteFormAnswer(.input(AskInputForm(mode: .multiline)), "yes", "a\u{7f}\nb", nil),
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), "no", "typed", nil),
        RemoteFormAnswer(.input(AskInputForm(mode: .line)), nil, "typed", nil),
        RemoteFormAnswer(.choices(remoteRadio), "yes", nil, ["c"]),
        RemoteFormAnswer(.choices(remoteRadio), "yes", nil, []),
        RemoteFormAnswer(.choices(remoteRadio), "yes", nil, ["a", "b"]),
        RemoteFormAnswer(.choices(remoteRadio), "yes", "text", ["a"]),
        RemoteFormAnswer(.choices(remoteCheckboxes), "yes", nil, ["b", "a"]),
        RemoteFormAnswer(.choices(remoteCheckboxes), "yes", nil, ["a", "a"]),
        RemoteFormAnswer(.choices(remoteCheckboxes), "yes", nil, nil),
        RemoteFormAnswer(.choices(remoteCheckboxes), "yes", "mine", ["a"]),
        RemoteFormAnswer(.choices(remoteRadioOther), "yes", "mine", ["a"]),
        RemoteFormAnswer(.choices(remoteRadioOther), "yes", "  ", []),
        RemoteFormAnswer(.choices(remoteCheckboxesOther), "yes", "a\tb", ["a"]),
    ])
    func aFormAnswerWithAPayloadItsFormWouldNotProduceIsRefused(answer: RemoteFormAnswer) throws {
        let (session, _) = try origin(kinds: [PresentationHub.askFormKind, PresentationHub.askOtherKind])
        let pending = PendingAsk(id: UUID().uuidString, title: "t", buttons: Self.buttons, form: answer.form, cancelID: "no")
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: Self.window)

        #expect(!store.resolveRemoteAsk(answer.frame(id: pending.id, owner: owner(of: session)), forSession: session.id))
        #expect(session.askPending?.id == pending.id)
    }

    @Test func closingTheCoveredPaneCancelsTheAskAndTellsThePresenter() throws {
        let (session, _) = try origin(split: true)
        let pending = ask()
        store.presentAskRemotely(pending, in: session, paneIdentity: session.splitPaneIdentity, window: Self.window)
        let frameCount = presenter.frames.count

        store.closeSplit(session.id)

        #expect(AskRegistry.shared.result(for: pending.id)?.result.result == .cancelled)
        #expect(Array(presenter.bodies.dropFirst(frameCount)) == [
            .askDismiss(PresentationAskRef(id: pending.id, owner: 1)),
            .layout(PresentationLayout(panes: [session.paneIdentity], primary: session.paneIdentity, shown: false, scratchShown: false)),
        ])
    }

    // a Mac showing the session kept the dead right pane after both shells of a parent exited together
    @Test func aRespawnTellsThePresenterItsSplitIsGone() throws {
        let (session, _) = try origin(split: true)
        _ = try store.addCompanion(to: session.id).get()
        let frameCount = presenter.frames.count

        #expect(store.closePrimaryPane(session.id) == .respawned)

        #expect(Array(presenter.bodies.dropFirst(frameCount)) == [
            .layout(PresentationLayout(panes: [session.paneIdentity], primary: session.paneIdentity, shown: false, scratchShown: false)),
        ])
    }

    @Test func aTakenBackTerminalAskIsDrawnHereAndALateAnswerIsRefused() throws {
        let (session, _) = try origin()
        let pending = ask()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: Self.window)
        let stale = PresentationAskAnswer(id: pending.id, owner: owner(of: session), button: "yes")

        #expect(store.takeBackRemoteAsk(forSession: session.id, owner: owner(of: session)) == nil)

        #expect(session.askPending?.id == pending.id)
        #expect(!session.askPresentedRemotely)
        #expect(!store.resolveRemoteAsk(stale, forSession: session.id))
    }

    @Test func aReplyToAnEarlierOfferOfTheAskToTheSameViewerIsRefused() throws {
        let (session, _) = try origin(kinds: [PresentationHub.offerIdentityKind, PresentationHub.pendingSnapshotKind,
                                              PresentationHub.jobTokenKind])
        let pending = ask()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: Self.window)
        let owner = owner(of: session)
        store.returnAskToPending(forSession: session.id, owner: owner)
        #expect(store.offerPendingAsk(forSession: session.id))
        let offers = presenter.bodies.compactMap { if case .askRequest(let r) = $0 { r.offer } else { nil } }
        let (first, second) = (try #require(offers.first), try #require(offers.last))
        #expect(first != second)

        #expect(!store.isPresentingRemotely(PresentationAskRef(id: pending.id, owner: owner, offer: first), forSession: session.id))
        #expect(!store.isPresentingRemotely(PresentationAskRef(id: pending.id, owner: owner), forSession: session.id))
        #expect(!store.resolveRemoteAsk(PresentationAskAnswer(id: pending.id, owner: owner, button: "yes", offer: first),
                                        forSession: session.id))
        #expect(store.resolveRemoteAsk(PresentationAskAnswer(id: pending.id, owner: owner, button: "yes", offer: second),
                                       forSession: session.id))
    }

    @Test func aViewerWithoutOfferIdentityIsAnsweredWithoutAnOffer() throws {
        let (session, _) = try origin()
        let pending = ask()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: Self.window)

        #expect(presenter.bodies.contains { if case .askRequest(let r) = $0 { r.offer == nil } else { false } })
        #expect(store.resolveRemoteAsk(PresentationAskAnswer(id: pending.id, owner: owner(of: session), button: "yes"),
                                       forSession: session.id))
    }

    private static let heldKinds = [PresentationHub.offerIdentityKind, PresentationHub.pendingSnapshotKind, PresentationHub.jobTokenKind]

    private func secondViewer(_ session: Session, kinds: [String] = Self.heldKinds) throws -> (gen: Int, sink: Sink) {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        _ = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        return (sink.frames[0].gen, sink)
    }

    private func requests(_ sink: Sink) -> [PresentationAsk] {
        sink.bodies.compactMap { if case .askRequest(let r) = $0 { r } else { nil } }
    }

    @Test func anAskMovesToAnotherViewerWithItsIdAndDeadlineAndOnlyThatViewersAnswerCounts() throws {
        let (session, _) = try origin(kinds: Self.heldKinds)
        var pending = ask()
        pending.deadline = Date().addingTimeInterval(60)
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: Self.window)
        let old = owner(of: session)
        let oldOffer = requests(presenter).last?.offer
        let next = try secondViewer(session)

        #expect(store.moveRemoteAsk(forSession: session.id, to: next.gen))

        #expect(presenter.bodies.last == .askDismiss(PresentationAskRef(id: pending.id, owner: old)))
        let moved = try #require(requests(next.sink).last)
        #expect(moved.id == pending.id)
        #expect(session.askPending?.deadline == pending.deadline)
        #expect(!store.resolveRemoteAsk(PresentationAskAnswer(id: pending.id, owner: old, button: "yes", offer: oldOffer),
                                        forSession: session.id))
        #expect(store.resolveRemoteAsk(PresentationAskAnswer(id: pending.id, owner: next.gen, button: "yes", offer: moved.offer),
                                       forSession: session.id))
        #expect(store.askRegistry.result(for: pending.id)?.result.id == "yes")
    }
}

private let remoteRadio = AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")])
private let remoteRadioOther = AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")],
                                             other: "Other")
private let remoteCheckboxesOther = AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")],
                                                  multiple: true, other: "Other")
private let remoteCheckboxes = AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")],
                                             multiple: true)

// a 65 KB argument line made CI's log drop every later line of the run, failures included
struct RemoteFormAnswer: Sendable, CustomTestStringConvertible {
    let form: AskForm
    let button: String?
    let text: String?
    let selected: [String]?

    init(_ form: AskForm, _ button: String?, _ text: String?, _ selected: [String]?) {
        self.form = form
        self.button = button
        self.text = text
        self.selected = selected
    }

    var testDescription: String {
        let shown = text.map { $0.count > 80 ? "\($0.count) characters" : $0.debugDescription } ?? "nil"
        return "form: \(form), button: \(button ?? "nil"), text: \(shown), selected: \(selected.map { "\($0)" } ?? "nil")"
    }

    func frame(id: String, owner: Int) -> PresentationAskAnswer {
        PresentationAskAnswer(id: id, owner: owner, button: button, text: text, selected: selected)
    }
}
