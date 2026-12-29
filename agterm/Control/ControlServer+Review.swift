import agtermCore
import Foundation

extension ControlServer {
    func openReview(_ target: String?, window: String?, options: ControlReviewOpenOptions) async -> ControlResponse {
        // `active` names the session selected when the command arrived, not after its files are read
        let store: AppStore, id: UUID
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        let request = options.request, directory = ReviewRegistry.shared.directory
        let source: ReviewSource
        switch await Task.detached(priority: .userInitiated, operation: { Result { try ReviewSource.read(request, in: directory) } }).value {
        case .success(let read): source = read
        case .failure(let error):
            return ControlResponse(ok: false, error: "review.open: \((error as? ReviewOpenError)?.message ?? error.localizedDescription)")
        }
        guard library.windowID(for: store) != nil, let session = store.session(withID: id) else {
            source.discard()
            return ControlResponse(ok: false, error: "no such session: \(target ?? "active")")
        }
        let wasBlocked = session.agentIndicator.status == .blocked
        switch store.openReview(source, in: id, pane: options.pane, sizePercent: options.sizePercent) {
        case .failure(let error): return ControlResponse(ok: false, error: "review.open: \(error.message)")
        case .success(let review):
            if !wasBlocked { soundBlocked(session, in: store) }
            return ControlDispatcher.reviewReply(review)
        }
    }

    func endReview(_ id: UUID, outcome: ReviewOutcome, with answers: ReviewAnswers?) async -> ReviewFailure? {
        guard outcome == .submitted else { return library.endReview(id, outcome, by: .control) }
        return await ReviewRegistry.shared.submit(id, revision: answers?.revision) { library.endReview(id, outcome, by: .control, with: answers) }
    }

    func moveReview(_ id: UUID, to target: String) async -> ReviewFailure? {
        switch resolver.resolveSessionTarget(target, window: nil) {
        case .failure(let response): return .refused(response.error ?? "no such session")
        case .success(let (_, session)): return await library.moveReview(id, to: session)
        }
    }

    func putReviewAside(_ id: UUID) async -> ReviewFailure? { await library.putReviewAside(id) }

    var remoteReviews: Set<UUID> { Set(reviewHosts.keys) }

    func runRemoteReview(_ request: ControlRequest, id: UUID) async -> ControlResponse {
        guard let host = reviewHosts[id], let command = request.remoteReview(id),
              let argv = try? RemoteSession.controlCommand(host: host, arguments: command.arguments, operands: command.operands) else {
            return ControlResponse(ok: false, error: "\(request.cmd.rawValue): the host that keeps the review cannot be addressed")
        }
        let result = await remoteRunner.run(argv, deadline: Self.remoteTreeDeadline)
        return (try? JSONDecoder().decode(ControlResponse.self, from: Data(result.stdout.utf8)))
            ?? ControlResponse(ok: false, error: "\(request.cmd.rawValue): \(host) did not answer", unanswered: true)
    }

    /// closeReviewKeptElsewhere closes the review a session here shows for another host, where closing its page here would
    /// leave it open there: one over another session goes home and any other is cancelled. nil when the slot holds none.
    func closeReviewKeptElsewhere(_ target: String?, window: String?, pane: OverlayPane?) async -> ControlResponse? {
        guard case .success(let (store, id)) = resolver.resolveSessionTarget(target, window: window), let session = store.session(withID: id),
              let page = pane.map({ session.paneOverlay($0)?.html }) ?? session.htmlOverlay, page.replicaOf != nil,
              page.source.reviewID != nil else { return nil }
        guard let review = replicaPages[page.id]?.review, review.state != nil else {
            return ControlResponse(ok: false, error: "the review is still loading")
        }
        let host = session.remoteHost ?? "the other host"
        let late = ControlResponse(ok: false, error: "session.overlay.close: \(host) did not answer", unanswered: true)
        // the exit goes on after that, since the link may come back with text still open here
        return await firstAnswer(within: .seconds(Self.remoteTreeDeadline), orElse: late) { answer in
            Task {
                let failure = await review.exit(.close)
                answer(failure.map { ControlResponse(ok: false, error: $0.message) } ?? ControlResponse(ok: true, result: ControlResult(id: id.uuidString)))
            }
        }
    }

    /// soundBlocked plays the default blocked sound where the user looks at `session`, as a hook's block does.
    private func soundBlocked(_ session: Session, in store: AppStore) {
        if store.presentStatusSoundRemotely(PresentationSound(name: nil), in: session, pane: session.agentIndicator.statusPane) { return }
        guard !store.snoozeHoldsDelivery(session), let name = settingsModel.settings.blockedStatusSoundName else { return }
        Task { await statusSoundPlayer.play(name) }
    }

    /// dispatchPage runs a request a page sent through its bridge, which may not close a review.
    func dispatchPage(_ request: ControlRequest) async -> ControlResponse {
        let refusal = HtmlBridge.reviewRefusal(request) { target, window, pane in
            guard case .success(let (store, id)) = resolver.resolveSessionTarget(target, window: window) else { return false }
            return store.session(withID: id)?.holdsReview(pane) == true
        }
        if let refusal { return refusal }
        return await dispatch(request)
    }
}
