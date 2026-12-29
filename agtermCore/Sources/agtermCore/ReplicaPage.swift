import Foundation

/// ReplicaPage is a viewer's record of a page it shows for an origin: whose stream it answers on, the origin's id, the
/// hand-over it was shown for, the last origin command it applied, and its text actions in order.
public struct ReplicaPage {
    public let session: UUID
    public let origin: UUID
    /// offer is the origin's hand-over this page was shown for, echoed on its state, its close and the results of the
    /// actions it ran.
    public let offer: Int?
    public private(set) var appliedSeq = 0
    /// channelLost marks a page taken down because its channel ended rather than closed by anyone; the origin decides
    /// what that ends.
    public var channelLost = false
    private var textActions: Task<Void, Never>?

    public init(session: UUID, origin: UUID, offer: Int?) {
        self.session = session
        self.origin = origin
        self.offer = offer
    }

    public mutating func noteApplied(_ seq: Int) { appliedSeq = max(appliedSeq, seq) }

    /// stamped is `state` as reported for this page, under its offer.
    public func stamped(_ state: PresentationPageState) -> PresentationPageState {
        var stamped = state
        stamped.offer = offer
        return stamped
    }

    /// closed is the report that this page left its slot, a loss of its channel told apart from anyone's close.
    public var closed: PresentationPageChange {
        PresentationPageChange(page: origin.uuidString, reason: channelLost ? PresentationPageChange.channelLost : nil, offer: offer)
    }

    public static func refusal(_ command: PresentationPageCommand, error: String) -> PresentationPageResult {
        PresentationPageResult(page: command.page, seq: command.seq, ok: false, error: error)
    }

    /// queueText runs `command`'s text action after the ones queued before it and answers it once. `perform` returns
    /// nil when the page the action was queued on is no longer shown, closed or replaced under the same origin id,
    /// which is refused rather than acted on in its successor.
    @MainActor
    public mutating func queueText(_ command: PresentationPageCommand,
                                   perform: @escaping @MainActor (TextPageAction) async -> (ControlResponse, PresentationPageState?)?,
                                   answer: @escaping @MainActor (PresentationPageResult) -> Void) {
        guard let action = TextPageAction(command) else { return answer(Self.refusal(command, error: "invalid text page action")) }
        let previous = textActions, offer = offer
        textActions = Task { @MainActor in
            await previous?.value
            guard let (response, state) = await perform(action) else { return answer(Self.refusal(command, error: "page not shown")) }
            answer(PresentationPageResult(page: command.page, seq: command.seq, ok: response.ok, text: response.result?.text,
                                          error: response.error, state: state?.text, folder: state?.folder, offer: offer))
        }
    }
}
