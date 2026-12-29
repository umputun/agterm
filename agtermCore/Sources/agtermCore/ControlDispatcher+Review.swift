import Foundation

extension ControlDispatcher {
    func dispatchReviewCommand(_ request: ControlRequest) async -> ControlResponse {
        let args = request.args?.review
        if request.cmd == .reviewOpen { return await dispatchReviewOpen(request) }
        let registry = ReviewRegistry.shared, elsewhere = actions.remoteReviews
        guard let named = args?.id, let id = registry.resolve(named, among: elsewhere) else {
            return ControlResponse(ok: false, error: "\(request.cmd.rawValue): no such review: \(args?.id ?? "")")
        }
        if elsewhere.contains(id), registry.entry(id) == nil, registry.answer(id) == nil {
            guard request.cmd != .reviewMove else {
                return ControlResponse(ok: false, error: "review.move: another host keeps the review, and only its own sessions can show it")
            }
            return await actions.runRemoteReview(request, id: id)
        }
        switch request.cmd {
        case .reviewShow where args?.content == true:
            return await showContent(id, path: args?.path)
        case .reviewShow, .reviewResult:
            return Self.reviewReply(id)
        case .reviewNote:
            guard let anchor = args?.anchor, let text = args?.text else {
                return ControlResponse(ok: false, error: "review.note requires a place and a text")
            }
            return reply(await registry.note(anchor, text, in: id), id)
        case .reviewAnswer:
            guard let answers = args?.answers, !answers.cards.isEmpty else {
                return ControlResponse(ok: false, error: "review.answer requires a card and an answer")
            }
            return edit(answers.edits, of: id, revision: answers.revision)
        case .reviewSubmit, .reviewCancel:
            let submits = request.cmd == .reviewSubmit
            if let failure = await actions.endReview(id, outcome: submits ? .submitted : .cancelled, with: submits ? args?.answers : nil) {
                return ControlResponse(ok: false, error: "\(request.cmd.rawValue): \(failure.message)")
            }
            return Self.reviewReply(id)
        case .reviewMove, .reviewLater:
            let failure: ReviewFailure?
            if request.cmd == .reviewLater {
                failure = await actions.putReviewAside(id)
            } else if let target = request.target {
                failure = await actions.moveReview(id, to: target)
            } else {
                return ControlResponse(ok: false, error: "review.move requires a session")
            }
            return failure.map { ControlResponse(ok: false, error: "\(request.cmd.rawValue): \($0.message)") } ?? Self.reviewReply(id)
        default:
            preconditionFailure("unexpected review command: \(request.cmd.rawValue)")
        }
    }

    private func dispatchReviewOpen(_ request: ControlRequest) async -> ControlResponse {
        guard let open = request.args?.review?.open else { return ControlResponse(ok: false, error: "review.open requires a file") }
        let pane: OverlayPane?
        switch parseOverlayPane(request.args?.pane) {
        case .rejected(let response): return response
        case .pane(let parsed): pane = parsed
        }
        let percent = request.args?.sizePercent
        if let percent, !(1...100).contains(percent) {
            return ControlResponse(ok: false, error: "review.open: --size-percent must be 1...100")
        }
        if pane != nil, percent != nil || open.fit == true { return ControlResponse(ok: false, error: PaneOverlayError.sizePercentConflict) }
        if open.kind == .html, !["html", "htm"].contains((open.file as NSString).pathExtension.lowercased()) {
            return ControlResponse(ok: false, error: "review.open: --render takes an .html or .htm file, not \((open.file as NSString).lastPathComponent)")
        }
        if open.kind == .folder, open.fit == true { return ControlResponse(ok: false, error: "review.open: --fit takes a text, not a folder") }
        if open.kind == .html, open.fit == true { return ControlResponse(ok: false, error: "review.open: --fit takes a text, not a rendered page") }
        if percent != nil, open.fit == true { return ControlResponse(ok: false, error: "review.open: --fit and --size-percent exclude each other") }
        return await actions.openReview(request.target, window: request.args?.window,
                                        options: ControlReviewOpenOptions(request: open, pane: pane, sizePercent: percent))
    }

    // without a revision a command applies to the draft as it is now
    private func edit(_ edits: [ReviewEdit], of id: UUID, revision: Int? = nil) -> ControlResponse {
        reply(ReviewRegistry.shared.apply(edits, to: id, revision: revision), id)
    }

    private func reply(_ result: Result<Int, ReviewFailure>, _ id: UUID) -> ControlResponse {
        switch result {
        case .success: return Self.reviewReply(id)
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        }
    }

    /// showContent describes open review `id` with its text; the text of a large diff takes a while to cut.
    private func showContent(_ id: UUID, path: String?) async -> ControlResponse {
        let registry = ReviewRegistry.shared
        guard let entry = registry.entry(id) else { return ControlResponse(ok: false, error: "review.show: an ended review keeps no text") }
        if case .folder(let files?)? = registry.source(id)?.content {
            guard let path else { return ControlResponse(ok: false, error: "review.show: name a file of the folder with --path") }
            guard let copy = files.copy(path) else { return ControlResponse(ok: false, error: "review.show: the review has no copy of \(path)") }
            guard let text = await Task.detached(operation: { files.text(of: copy) }).value else {
                return ControlResponse(ok: false, error: "review.show: \(path) has no text")
            }
            var review = ControlReview(entry)
            review.pictures = registry.source(id)?.pictures != ReviewPictures() || FileManager.default.fileExists(atPath: ReviewFiles.pictures(beside: copy.content))
            review.content = text
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, review: review))
        }
        guard path == nil else { return ControlResponse(ok: false, error: "review.show: --path is for a review of a folder") }
        guard let source = registry.source(id), let body = ReviewResource.text.body(of: id, in: registry) else {
            return ControlResponse(ok: false, error: "review.show: the reviewed text cannot be read")
        }
        var review = ControlReview(entry)
        review.pictures = source.pictures != ReviewPictures()
        review.content = await Task.detached { body().map { String(decoding: $0, as: UTF8.self) } }.value
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, review: review))
    }

    /// reviewReply describes review `id`, open or ended.
    public static func reviewReply(_ id: UUID) -> ControlResponse {
        let registry = ReviewRegistry.shared
        guard let review = registry.entry(id).map(ControlReview.init) ?? registry.answer(id).map(ControlReview.init) else {
            return ControlResponse(ok: false, error: ReviewFailure.unknown.message)
        }
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, review: review))
    }
}

/// ControlReviewOpenOptions is a checked `review.open`.
public struct ControlReviewOpenOptions: Equatable, Sendable {
    public let request: ReviewOpenRequest
    public let pane: OverlayPane?
    public let sizePercent: Int?
}
