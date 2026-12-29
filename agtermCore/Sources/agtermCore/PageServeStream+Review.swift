import Foundation
import Observation

/// ReviewVersion is which draft of a review a screen knows.
struct ReviewVersion: Equatable {
    var revision: Int
    var unsaved: Bool
}

/// ReviewChannelState is what a review page's channel knows beyond any other page's.
@MainActor
final class ReviewChannelState {
    /// seen is the draft the viewer knows.
    var seen: ReviewVersion?
    /// unsent is true while the viewer holds text that has not arrived.
    var unsent = false
    /// parting is the last text of the screen that had the review before, which every first read waits for.
    fileprivate var parting: Task<Void, Never>?
    fileprivate var parted = false
    fileprivate var flushes: [@MainActor (ReviewFlush) -> Void] = []
    /// token names the flush that stopped the viewer's input, until it is resumed.
    fileprivate var token: UUID?
    fileprivate var answer: ReviewFlush?
    fileprivate var draining = false
    /// finished is true once the viewer said its screen closed; nothing more is taken from it.
    fileprivate var finished = false
    fileprivate(set) var ended = false
    fileprivate var timer: Task<Void, Never>?
}

// MARK: - The channel of a review page, on the machine that holds the review

extension PageServeStream {
    /// ownsReview is whether this channel is the one its page is shown through now.
    var ownsReview: Bool {
        guard !ending, attachment == nil, !review.finished, let id = source.reviewID else { return false }
        return review.draining ? ReviewRegistry.shared.isDraining(id, from: self) : host?.pageServeStreams[page] === self
    }

    func serveReview(id: Int, name: String) {
        guard ownsReview, let reviewID = source.reviewID, let part = ReviewResource(rawValue: name) else {
            return serve(id: id, mimeType: "", body: nil)
        }
        if part == .state {
            // the page that showed the review here may still hold its last keys
            if !review.parted, let last = ReviewRegistry.shared.screen(of: reviewID), last !== self {
                let parting = review.parting ?? Task { await last.part() }
                review.parting = parting
                Task {
                    await parting.value
                    review.parted = true
                    serveReview(id: id, name: name)
                }
                return
            }
            followReview()
        }
        serve(id: id, mimeType: "application/octet-stream", body: part.body(of: reviewID, in: .shared))
    }

    /// takeReview checks and applies one request in the same main-actor turn, so a screen that no longer shows the review
    /// changes nothing.
    func takeReview(id: Int, data: Data) {
        guard ownsReview, let reviewID = source.reviewID, let host else { return reply(.failure(id: id, error: "page closed")) }
        guard let request = try? JSONDecoder().decode(ReviewRequest.self, from: data) else {
            return reply(.failure(id: id, error: "not a review request"))
        }
        let registry = ReviewRegistry.shared
        if review.seen == nil {
            guard case .flushed = request else { return answer(id, .failed(.refused("the review was not read yet"))) }
        }
        switch request {
        case .edit(let edit, let revision, let version):
            let result = registry.apply(edit, to: reviewID, revision: revision, version: version)
            if case .failure(.stale) = result {} else { review.seen = registry.version(reviewID) }
            switch result {
            case .success, .failure(.notSaved): if review.draining { limitDrain() }
            case .failure: break
            }
            switch result {
            case .success(let revision): answer(id, .done(revision: revision))
            case .failure(let failure): answer(id, .failed(failure))
            }
        case .submit(let revision):
            guard let current = registry.version(reviewID)?.revision, current == revision else {
                return answer(id, .failed(registry.version(reviewID).map { .stale($0.revision) } ?? .unknown))
            }
            close(id, reviewID, .submit, host: host)
        case .cancel: close(id, reviewID, .cancel, host: host)
        case .later: close(id, reviewID, .later, host: host)
        case .close: close(id, reviewID, .close, host: host)
        case .refusedTextGone:
            answer(id, .done(revision: registry.version(reviewID)?.revision ?? 0))
            registry.retryMove(reviewID)
        case .unsent(let unsent):
            review.unsent = unsent
            answer(id, .done(revision: registry.version(reviewID)?.revision ?? 0))
        case .flushed(let token, let flush):
            answer(id, .done(revision: registry.version(reviewID)?.revision ?? 0))
            flushed(token, flush)
        }
    }

    // the page leaves its slot with the review, which would shut this channel before the answer is written
    private func close(_ id: Int, _ reviewID: UUID, _ exit: ReviewExit, host: any PageServeHost) {
        guard !review.draining else { return answer(id, .failed(.refused("the review is moving to another screen"))) }
        host.pageServeStreams[page] = nil
        if let failure = host.closeReview(reviewID, exit) {
            host.pageServeStreams[page] = self
            return answer(id, .failed(failure))
        }
        // a review that went home is offered there at once, and nothing more is to come from here
        review.finished = true
        ReviewRegistry.shared.removeScreen(self, of: reviewID)
        guard let line = try? PageServeCodec.encode(Self.frame(id, .done(revision: 0))), owner.sendFinal(line) else { return shutdown() }
    }

    private func answer(_ id: Int, _ receipt: ReviewReceipt) { reply(Self.frame(id, receipt)) }

    private static func frame(_ id: Int, _ receipt: ReviewReceipt) -> PageServeFrame {
        guard let data = try? JSONEncoder().encode(receipt) else { return .failure(id: id, error: "answer could not be encoded") }
        return .reply(id: id, response: String(decoding: data, as: UTF8.self))
    }

    func send(_ message: ReviewPush) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        push(.reviewPush(data: data))
    }

    /// followReview tells the viewer of each change it did not make itself, from the first time it reads the draft.
    private func followReview() {
        guard let id = source.reviewID else { return }
        let first = review.seen == nil
        review.seen = ReviewRegistry.shared.version(id)
        guard first else { return }
        ReviewRegistry.shared.setScreen(self, of: id)
        watchReview(id)
    }

    private func watchReview(_ id: UUID) {
        guard !ending else { return }
        withObservationTracking { _ = ReviewRegistry.shared.entry(id) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchReview(id)
                guard let now = ReviewRegistry.shared.version(id), now != self.review.seen else { return }
                self.review.seen = now
                self.send(.refresh)
            }
        }
    }
}

// MARK: - What the viewer typed, before the review leaves it

extension PageServeStream: ReviewScreen {
    /// drainLimit bounds how long a channel taken off its page may go without delivering an edit.
    static let drainLimit: Duration = .seconds(30)

    public var name: String { "the device showing it" }

    public func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        if review.ended { return done(.lost) }
        if let answer = review.answer { return done(answer) }
        review.flushes.append(done)
        guard review.token == nil, !review.draining else { return }
        let token = UUID()
        review.token = token
        send(.flush(token))
    }

    public func resume() {
        guard !review.ended, !review.draining, let token = review.token else { return }
        review.token = nil
        review.answer = nil
        settle(.refused("it was called off"))
        send(.resume(token))
    }

    /// drain takes the channel off its page and keeps it until the viewer has sent everything typed there.
    public func drain() {
        guard let id = source.reviewID, !ending, !review.finished, ReviewRegistry.shared.entry(id) != nil else { return shutdown() }
        review.draining = true
        ReviewRegistry.shared.drain(id, from: self)
        limitDrain()
    }

    private func limitDrain() {
        review.timer?.cancel()
        review.timer = Task { [weak self] in
            try? await Task.sleep(for: Self.drainLimit)
            if !Task.isCancelled { self?.shutdown() }
        }
    }

    private func flushed(_ token: UUID?, _ flush: ReviewFlush) {
        guard token == nil || token == review.token else { return }
        review.answer = flush
        settle(flush)
        guard token == nil || review.draining, let id = source.reviewID else { return }
        review.finished = true
        switch flush {
        case .saved, .unsaved: break
        case .refused, .lost: ReviewRegistry.shared.noteLoss(id)
        }
        // the viewer closes the channel once it has read the answer
        if review.draining { ReviewRegistry.shared.drained(id, from: self) }
    }

    private func settle(_ flush: ReviewFlush) {
        let waiting = review.flushes
        review.flushes = []
        for done in waiting { done(flush) }
    }

    /// reviewChannelEnded runs once however the channel went away.
    func reviewChannelEnded() {
        guard let id = source.reviewID, !review.ended else { return }
        review.ended = true
        review.timer?.cancel()
        let registry = ReviewRegistry.shared
        // a viewer asked for its last text may have had some it never told of
        let isConfirmed = review.finished || review.answer == .saved || review.answer == .unsaved
        if review.unsent || review.token != nil, !isConfirmed { registry.noteLoss(id) }
        registry.removeScreen(self, of: id)
        settle(.lost)
        registry.drained(id, from: self)
    }
}
