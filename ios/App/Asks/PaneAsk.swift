import agtermCore
import Foundation
import Observation

/// PaneAsk is one ask the host handed to the phone: the request, the user's draft and whether it was answered.
/// A request the host offers again after a move is a new PaneAsk, so a draft never outlives the offer it was typed for.
@MainActor
@Observable
final class PaneAsk {
    let request: PresentationAsk
    /// deadline is when the host gives up on the ask, nil when it set none.
    let deadline: Date?
    var draft: AskDraft
    /// sent is set once the answer went out; the card then waits for the host to take it down.
    private(set) var sent = false
    @ObservationIgnored private let pending: PendingAsk

    init(_ request: PresentationAsk, now: Date) {
        self.request = request
        deadline = request.remaining.map { now.addingTimeInterval($0) }
        draft = AskDraft(form: request.form)
        pending = PendingAsk(id: request.id, title: request.title, message: request.message, buttons: request.buttons,
                             defaultID: request.defaultID, destructiveID: request.destructiveID, form: request.form,
                             cancelID: request.cancelID)
    }

    /// ref names this offer of the ask, for a refusal.
    var ref: PresentationAskRef { PresentationAskRef(id: request.id, owner: request.owner, offer: request.offer) }

    /// matches says whether a dismissal names this ask; the host's dismissals carry no offer.
    func matches(_ ref: PresentationAskRef) -> Bool {
        ref.id == request.id && ref.owner == request.owner && (ref.offer == nil || ref.offer == request.offer)
    }

    func expired(at now: Date) -> Bool { deadline.map { $0 <= now } ?? false }

    /// valid says whether the button at `index` would answer with what the draft holds, by the host's own rules.
    func valid(buttonAt index: Int) -> Bool { payload(buttonAt: index) != nil }

    /// answer marks the ask sent and returns its answer, nil when it is already sent, expired or the draft does not
    /// pass the host's rules for that button.
    func answer(buttonAt index: Int, now: Date) -> PresentationAskAnswer? {
        guard !sent, !expired(at: now), let answer = payload(buttonAt: index) else { return nil }
        sent = true
        return answer
    }

    private func payload(buttonAt index: Int) -> PresentationAskAnswer? {
        guard let result = pending.answer(buttonAt: index, draft: draft) else { return nil }
        guard result.result == .answered else {
            return PresentationAskAnswer(id: request.id, owner: request.owner, button: nil, offer: request.offer)
        }
        guard let button = result.id, pending.validatedAnswer(buttonID: button, text: result.text, selected: result.selected) != nil else {
            return nil
        }
        return PresentationAskAnswer(id: request.id, owner: request.owner, button: button, text: result.text,
                                     selected: result.selected, offer: request.offer)
    }
}
