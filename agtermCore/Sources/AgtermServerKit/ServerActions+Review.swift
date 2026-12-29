import Foundation
import agtermCore

/// Reviews of files on the server's host. The server keeps them and their answers; a connected Mac shows them.
extension ServerActions {
    public func openReview(_ target: String?, window: String?, options: ControlReviewOpenOptions) async -> ControlResponse {
        if let refusal = windowRefusal(window) { return refusal }
        // `active` names the session selected when the command arrived, not after its files are read
        let id: UUID
        switch resolveSession(target) {
        case .failure(let refusal): return refusal.response
        case .success(let session): id = session.id
        }
        let request = options.request, directory = ReviewRegistry.shared.directory
        let source: ReviewSource
        switch await Task.detached(operation: { Result { try ReviewSource.read(request, in: directory) } }).value {
        case .success(let read): source = read
        case .failure(let error):
            return ControlResponse(ok: false, error: "review.open: \((error as? ReviewOpenError)?.message ?? error.localizedDescription)")
        }
        guard let session = store.session(withID: id) else {
            source.discard()
            return ControlResponse(ok: false, error: "no such session: \(target ?? "active")")
        }
        let wasBlocked = session.agentIndicator.status == .blocked
        switch store.openReview(source, in: id, pane: options.pane, sizePercent: options.sizePercent) {
        case .failure(let error): return ControlResponse(ok: false, error: "review.open: \(error.message)")
        case .success(let review):
            if !wasBlocked { _ = store.presentStatusSoundRemotely(PresentationSound(name: nil), in: session, pane: session.agentIndicator.statusPane) }
            return ControlDispatcher.reviewReply(review)
        }
    }

    public func endReview(_ id: UUID, outcome: ReviewOutcome, with answers: ReviewAnswers?) async -> ReviewFailure? {
        guard outcome == .submitted else { return store.endReview(id, outcome, by: .control) }
        return await ReviewRegistry.shared.submit(id, revision: answers?.revision) { store.endReview(id, outcome, by: .control, with: answers) }
    }

    public func moveReview(_ id: UUID, to target: String) async -> ReviewFailure? {
        switch resolveSession(target) {
        case .failure(let refusal): return .refused(refusal.response.error ?? "no such session")
        case .success(let session): return await store.moveReview(id, to: session.id)
        }
    }

    public func putReviewAside(_ id: UUID) async -> ReviewFailure? { await store.putReviewAside(id) }
}
