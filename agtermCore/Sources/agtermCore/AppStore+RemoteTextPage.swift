import Foundation

/// RemoteTextOutcome is how a text page action addressed to a slot ended on the origin.
public enum RemoteTextOutcome: Equatable, Sendable {
    /// local: the slot holds no page the presenting Mac runs text actions on, so the local path answers, its
    /// refusals included.
    case local
    /// answered: the presenter's result, whose state this store already applied.
    case answered(PresentationPageResult)
    case failed(String)

    /// response is the control reply for session `id` to an outcome the presenting Mac settled; nil for `.local`,
    /// which the caller answers.
    public func response(session id: UUID) -> ControlResponse? {
        switch self {
        case .local: nil
        case .failed(let error): ControlResponse(ok: false, error: error)
        case .answered(let result) where result.ok: ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: result.text))
        case .answered(let result): ControlResponse(ok: false, error: result.error)
        }
    }
}

/// TextPageAction is one control action on a text page. It travels to the presenting Mac as a page command and runs
/// there as the local command does.
public enum TextPageAction: Equatable, Sendable {
    case follow(ControlToggleMode)
    case wrap(ControlToggleMode)
    case expand(ControlToggleMode)
    case search(TextSearchRequest)
    case changes(forward: Bool)
    case files(String)
    /// openFile and diff act on a Files page.
    case openFile(String)
    case diff(ControlToggleMode)

    /// init reads the action a page command carries; nil for one that is not a whole text action.
    public init?(_ command: PresentationPageCommand) {
        if command.action == .files {
            guard let file = command.file, !file.isEmpty else { return nil }
            self = .files(file)
            return
        }
        if command.action == .openFile {
            guard let file = command.file, !file.isEmpty else { return nil }
            self = .openFile(file)
            return
        }
        switch (command.action, command.toggle, command.query, command.step) {
        case (.follow, let mode?, nil, nil): self = .follow(mode)
        case (.wrap, let mode?, nil, nil): self = .wrap(mode)
        case (.expand, let mode?, nil, nil): self = .expand(mode)
        case (.diff, let mode?, nil, nil): self = .diff(mode)
        case (.search, nil, let query?, nil): self = .search(.query(query))
        case (.search, nil, nil, .next?): self = .search(.next)
        case (.search, nil, nil, .prev?): self = .search(.previous)
        case (.search, nil, nil, .close?): self = .search(.close)
        case (.changes, nil, nil, .next?): self = .changes(forward: true)
        case (.changes, nil, nil, .prev?): self = .changes(forward: false)
        default: return nil
        }
    }

    /// command is the page command carrying this action; a query is cut to `TextSearch.maxQuery`, which keeps the frame
    /// inside its cap.
    func command(page: String, seq: Int) -> PresentationPageCommand {
        switch self {
        case .follow(let mode): PresentationPageCommand(page: page, seq: seq, action: .follow, toggle: mode)
        case .wrap(let mode): PresentationPageCommand(page: page, seq: seq, action: .wrap, toggle: mode)
        case .expand(let mode): PresentationPageCommand(page: page, seq: seq, action: .expand, toggle: mode)
        case .search(.query(let query)):
            PresentationPageCommand(page: page, seq: seq, action: .search, query: String(query.prefix(TextSearch.maxQuery)))
        case .search(.next): PresentationPageCommand(page: page, seq: seq, action: .search, step: .next)
        case .search(.previous): PresentationPageCommand(page: page, seq: seq, action: .search, step: .prev)
        case .search(.close): PresentationPageCommand(page: page, seq: seq, action: .search, step: .close)
        case .changes(let forward): PresentationPageCommand(page: page, seq: seq, action: .changes, step: forward ? .next : .prev)
        case .files(let file): PresentationPageCommand(page: page, seq: seq, action: .files, file: String(file.prefix(TextFiles.maxPath)))
        case .openFile(let file): PresentationPageCommand(page: page, seq: seq, action: .openFile, file: file)
        case .diff(let mode): PresentationPageCommand(page: page, seq: seq, action: .diff, toggle: mode)
        }
    }
}

struct RemoteTextWait: Hashable {
    let job: String
    let seq: Int
}

// MARK: - Text page actions on a page the presenting Mac shows, on the origin

extension AppStore {
    /// remoteTextAction runs `action` on the page the presenting Mac shows in `pane`'s slot and waits for its result,
    /// at most `remoteTextDeadline`. A presenter that does not list `page.text`, or `page.files` for a file jump or
    /// `page.expand` for an expand, is never sent one: it cannot decode the action and would end the whole presentation.
    /// An expand of a CSV or TSV page needs `page.table` too, since an older presenter has no columns to show.
    public func remoteTextAction(_ sessionID: UUID, pane: OverlayPane?, _ action: TextPageAction) async -> RemoteTextOutcome {
        guard let session = session(withID: sessionID), let slot = session.remoteOverlays.slot(pane), slot.page != nil
        else { return .local }
        // a headless origin holds the page with no owner until a viewer takes it
        guard let hub = presentationHub, let owner = slot.owner, hub.isConnected(owner: owner) else {
            return .failed(OverlayResultError.viewerGone)
        }
        guard hub.supports(PresentationHub.pageTextKind, owner: owner) else { return .local }
        let isFolder = slot.page?.overlay.source.folderRoot != nil
        switch action {
        case .openFile, .diff: if !isFolder { return .local }
        default: break
        }
        if case .files = action, !hub.supports(PresentationHub.pageFilesKind, owner: owner) { return .local }
        if case .expand = action, !hub.supports(PresentationHub.pageExpandKind, owner: owner) { return .local }
        if case .expand = action, slot.page?.overlay.isTable == true, !hub.supports(PresentationHub.pageTableKind, owner: owner) {
            return .local
        }
        var seq = 0
        session.remoteOverlays.updatePage(slot.job) { seq = $0.nextSeq() }
        let wait = RemoteTextWait(job: slot.job, seq: seq)
        let command = action.command(page: slot.job, seq: seq)
        // an action on the shown file waits behind a diff still being made
        let deadline = isFolder ? PresentationPageResult.folderDeadline : remoteTextDeadline
        return await withCheckedContinuation { continuation in
            // registered before the send, which can drop a stalled viewer and end the page synchronously
            remoteTextWaits[wait] = continuation
            guard hub.send(.pageCommand(command), toOwner: owner) else {
                return settleRemoteText(wait, .failed(OverlayResultError.viewerGone))
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: deadline)
                self?.settleRemoteText(wait, .failed(OverlayResultError.presenterSilent))
            }
        }
    }

    /// receiveRemoteTextResult applies the state a result from viewer `sender` carries, then answers the action waiting
    /// for it. A result from a viewer that does not hold the page is dropped.
    func receiveRemoteTextResult(_ result: PresentationPageResult, in session: Session, from sender: Int) {
        guard let slot = session.remoteOverlays.slot(job: result.page), slot.owner == sender else { return }
        // the wait is matched by seq, never reused across offers; only the state belongs to the current one
        var changed = false
        if slot.page?.offer == result.offer {
            session.remoteOverlays.updatePage(result.page) { changed = $0.apply(result) }
        }
        if changed { scheduleTreeChanged() }
        settleRemoteText(RemoteTextWait(job: result.page, seq: result.seq), .answered(result))
    }

    /// settleRemoteTextWaits answers every action still waiting on page `job`, which ended or was taken back.
    func settleRemoteTextWaits(job: String) {
        for wait in remoteTextWaits.keys where wait.job == job { settleRemoteText(wait, .failed(OverlayResultError.viewerGone)) }
    }

    private func settleRemoteText(_ wait: RemoteTextWait, _ outcome: RemoteTextOutcome) {
        remoteTextWaits.removeValue(forKey: wait)?.resume(returning: outcome)
    }
}
