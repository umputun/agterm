import agtermCore
import Foundation

extension ControlServer: CompanionDuplicating {}

extension ControlServer {
    static let companionMoveError = "a companion moves only among its siblings; use --parent to move it under another session, "
        + "or --top-level to make it a top-level session"

    /// pageCompanionRefusal answers a request a page session cannot take, before any command runs.
    func pageCompanionRefusal(_ request: ControlRequest) -> ControlResponse? {
        PageSessionRefusal.refusal(request) { target, window in
            guard case .success(let (store, id)) = resolver.resolveSessionTarget(target, window: window) else { return false }
            return store.session(withID: id)?.content == .page
        }
    }

    func createCompanion(_ target: String?, options: CompanionOptions, window: String?) async -> ControlResponse {
        let (store, id): (AppStore, UUID)
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        if store.session(withID: id)?.remoteHost != nil {
            return await createRemoteCompanion(.terminal(options), of: id, in: store, selection: AttachSelection(select: options.select))
        }
        return createLocalCompanion(id, in: store, options: options)
    }

    private func createLocalCompanion(_ id: UUID, in store: AppStore, options: CompanionOptions) -> ControlResponse {
        switch store.addCompanion(to: id, options: options, recordsHistory: false) {
        case .failure:
            return ControlResponse(ok: false, error: "could not create companion")
        case .success(let companion):
            if options.select, store === library.activeStore { actions.focusActiveSession() }
            return ControlResponse(ok: true, result: ControlResult(id: companion.id.uuidString,
                                                                   parent: companion.parentID?.uuidString))
        }
    }

    // a batch of companions alone that moved nothing was refused, while one carrying a parent may be a no-op
    func refusesCompanionMove(_ ids: [UUID], in store: AppStore) -> Bool {
        ids.allSatisfy { store.session(withID: $0)?.parentID != nil }
    }

    /// closeRoots are the ids a close acts on: a companion named beside its parent leaves the list, since the
    /// parent's close takes it and records it in the parent's group.
    func closeRoots(_ ids: [UUID], in store: AppStore) -> [UUID] {
        let named = Set(ids)
        return ids.filter { store.session(withID: $0)?.parentID.map(named.contains) != true }
    }

    func createPageCompanion(_ target: String?, window: String?, options requested: ControlSessionOverlayOpenOptions) async -> ControlResponse {
        if case .success(let (store, id)) = resolver.resolveSessionTarget(target, window: window),
           store.session(withID: id)?.remoteHost != nil {
            // the page would load the origin's loopback here, where nothing answers for it
            if case .url(let url) = requested.page, HtmlSource.namesLoopback(url.absoluteString) {
                return ControlResponse(ok: false, error: "a loopback page cannot be a companion of a remote session")
            }
            if requested.persistent, let failure = HtmlOverlayRegistry.shared.persistentStoreFailure() {
                return ControlResponse(ok: false, error: "session.companion.page: \(failure)")
            }
            return await createRemoteCompanion(.page(requested), of: id, in: store, selection: AttachSelection(select: requested.follow))
        }
        return resolver.resolveSession(target, window: window) { store, id in
            guard let page = requested.page else { return ControlResponse(ok: false, error: OverlayHtmlError.companionNeedsPage) }
            if let refusal = requested.page?.markdownPath.flatMap(markdownFileRefusal) { return refusal }
            let options = withMarkdownLinks(requested)
            if options.persistent, let failure = HtmlOverlayRegistry.shared.persistentStoreFailure() {
                return ControlResponse(ok: false, error: "session.companion.page: \(failure)")
            }
            let overlay = HtmlOverlay(pageRow: page, options: options)
            switch store.addPageCompanion(to: id, overlay: overlay, select: options.follow,
                                          backgroundColor: options.backgroundColor) {
            case .failure(.remoteParent):
                return ControlResponse(ok: false, error: "companions of a remote session are not supported yet")
            case .failure:
                return ControlResponse(ok: false, error: "could not create page companion")
            case .success(let companion):
                if options.persistent {
                    _ = HtmlOverlayRegistry.shared.page(for: overlay, store: store, backgroundColor: options.backgroundColor)
                }
                return ControlResponse(ok: true, result: ControlResult(id: companion.id.uuidString, pageID: overlay.id.uuidString,
                                                                       parent: companion.parentID?.uuidString))
            }
        }
    }

    /// createPageSession opens a top-level page after the target's group; a remote target only places it.
    func createPageSession(_ target: String?, window: String?, options requested: ControlSessionOverlayOpenOptions) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            guard let page = requested.page else { return ControlResponse(ok: false, error: OverlayHtmlError.pageSessionNeedsPage) }
            if let refusal = requested.page?.markdownPath.flatMap(markdownFileRefusal) { return refusal }
            let options = withMarkdownLinks(requested)
            if options.persistent, let failure = HtmlOverlayRegistry.shared.persistentStoreFailure() {
                return ControlResponse(ok: false, error: "session.page: \(failure)")
            }
            let overlay = HtmlOverlay(pageRow: page, options: options)
            switch store.addPageSession(after: id, overlay: overlay, select: options.follow, backgroundColor: options.backgroundColor) {
            case .failure:
                return ControlResponse(ok: false, error: "could not create page session")
            case .success(let session):
                if options.persistent {
                    _ = HtmlOverlayRegistry.shared.page(for: overlay, store: store, backgroundColor: options.backgroundColor)
                }
                return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString, pageID: overlay.id.uuidString))
            }
        }
    }

    func convertToCompanion(_ target: String?, window: String?) -> ControlResponse {
        convertToCompanion(target, window: window, focus: true)
    }

    /// convertToCompanion with `focus` false leaves the selection and first responder alone, for a conversion a
    /// viewer of this Mac's catalog asked for.
    func convertToCompanion(_ target: String?, window: String?, focus: Bool) -> ControlResponse {
        let (store, id): (AppStore, UUID)
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        switch store.convertToCompanion(id, recordsHistory: false, opens: focus) {
        case .failure(let refusal):
            return ControlResponse(ok: false, error: refusal.message)
        case .success(let parent):
            if focus, store === library.activeStore { actions.focusActiveSession() }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, parent: parent.id.uuidString))
        }
    }

    /// moveCompanion resolves the parent in the companion's own window only, as `session.move` resolves its anchor,
    /// so a short prefix stays unambiguous and a parent in another window reads as `no such session`.
    func moveCompanion(_ target: String?, parent: String, index: Int?, window: String?) async -> ControlResponse {
        let (store, id): (AppStore, UUID)
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        return resolver.resolve(parent, candidates: store.workspaces.flatMap { $0.sessions.map(\.id) },
                                active: store.selectedSessionID, noun: "session") { parentID in
            if case .failure(let refusal) = store.moveCompanion(id, under: parentID, at: index) {
                return ControlResponse(ok: false, error: refusal.message)
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, parent: parentID.uuidString))
        }
    }

    /// promoteCompanion resolves the workspace or anchor in the companion's own window only, as `moveCompanion` does.
    func promoteCompanion(_ target: String?, placement: ControlCompanionPromotion, window: String?) async -> ControlResponse {
        let (store, id): (AppStore, UUID)
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        switch promotionTarget(placement, in: store) {
        case .failure(let response):
            return response
        case .success(let promotion):
            if case .failure(let refusal) = store.promoteCompanion(id, to: promotion) {
                return ControlResponse(ok: false, error: refusal.message)
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    /// promotionTarget resolves a promotion's workspace or anchor in `store`, for this handler and the attached route.
    func promotionTarget(_ placement: ControlCompanionPromotion, in store: AppStore) -> ControlTargetResolver.Resolution<CompanionPromotion> {
        let refusal = { (noun: String, target: String, resolution: TargetResolution) in
            ControlResponse(ok: false, error: ControlResolve.errorMessage(noun: noun, target: target, resolution: resolution))
        }
        switch placement {
        case .afterOwnGroup:
            return .success(.afterOwnGroup)
        case .workspace(let target):
            let resolution = store.resolveWorkspaceTarget(target)
            guard case .resolved(let id) = resolution else { return .failure(refusal("workspace", target, resolution)) }
            return .success(.workspace(id, slot: nil))
        case .beside(let anchor, let after):
            let resolution = ControlResolve.resolve(anchor, candidates: store.workspaces.flatMap { $0.sessions.map(\.id) },
                                                    active: store.selectedSessionID)
            guard case .resolved(let id) = resolution else { return .failure(refusal("session", anchor, resolution)) }
            return .success(.beside(id, after: after))
        }
    }

    func duplicateAsCompanion(_ target: String?, window: String?, select: Bool) async -> ControlResponse {
        let (store, id): (AppStore, UUID)
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        if store.session(withID: id)?.remoteHost != nil {
            return await createRemoteCompanion(.duplicate, of: id, in: store, selection: AttachSelection(select: select))
        }
        switch duplicateCompanion(of: id, in: store, select: select) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let copy):
            if select, store === library.activeStore { actions.focusActiveSession() }
            return ControlResponse(ok: true, result: ControlResult(id: copy.id.uuidString, parent: copy.parentID?.uuidString))
        }
    }

    /// duplicateCompanion plans every pane of the source before creating anything, so one refused pane
    /// leaves the tree as it was.
    func duplicateCompanion(of id: UUID, in store: AppStore, select: Bool,
                            recordsHistory: Bool = false) -> Result<Session, CompanionDuplicateFailure> {
        guard let source = store.session(withID: id) else { return .failure(.init(message: "no such session")) }
        guard source.remoteHost == nil else { return .failure(.init(message: "companions of a remote session are not supported yet")) }
        guard source.content == .terminal else { return .failure(.init(message: "a page session has no terminal to duplicate")) }
        // a visible program over the panes is what the user sees running; copying the covered shell instead is wrong
        guard !source.programOverlayVisible else {
            return .failure(.init(message: "a program overlay covers the session; nothing was created"))
        }
        let leaders = zmxClient?.sessionLeaderPIDs()
        if zmxClient != nil { zmxForegroundResolver?.acceptLeaderSnapshot(leaders) }
        let shell = ProcessInfo.processInfo.environment["SHELL"].map(CommandRestore.basename)
        func plan(_ surface: TerminalSurface?, pane: CommandContext.Pane) -> Result<DuplicateReplay.Plan, CompanionDuplicateFailure> {
            if source.paneOverlay(pane == .left ? .left : .right).map({ $0.html == nil && !$0.hidden }) == true {
                return .failure(.init(message: "\(pane.rawValue) pane is covered by a program overlay; nothing was created"))
            }
            guard let view = surface as? GhosttySurfaceView, view.isRealized else {
                return .failure(.init(message: "\(pane.rawValue) pane is not realized; nothing was created"))
            }
            let observation = ForegroundProcess.replayObservation(
                for: view, shellBasename: shell, zmxResolver: zmxForegroundResolver,
                leader: view.zmxSessionName.flatMap { leaders?[$0] })
            return DuplicateReplay.resolve(observation, pane: pane.rawValue, fallbackDirectory: source.cwd(for: pane),
                                           shell: shell, denylist: GhosttyApp.shared.restoreDenylist).mapError { CompanionDuplicateFailure(message: $0.message) }
        }
        let left: DuplicateReplay.Plan
        switch plan(source.surface, pane: .left) {
        case .failure(let message): return .failure(message)
        case .success(let value): left = value
        }
        var right: DuplicateReplay.Plan?
        if source.hasSplit {
            switch plan(source.splitSurface, pane: .right) {
            case .failure(let message): return .failure(message)
            case .success(let value): right = value
            }
        }
        return store.duplicateAsCompanion(of: id, left: left, right: right, axis: source.splitAxis,
                                          ratio: source.splitRatio, select: select, recordsHistory: recordsHistory)
            .mapError { _ in CompanionDuplicateFailure(message: "could not create companion") }
    }

    /// The ids a close of `ids` removes, each root followed by its companions; computed before the close
    /// because the companions are gone after it.
    func closingGroup(_ ids: [UUID], in store: AppStore) -> [UUID] {
        closeRoots(ids, in: store).flatMap { [$0] + store.companions(of: $0).map(\.id) }
    }

    func setSessionExpansion(_ target: String?, window: String?, expanded: Bool) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            guard actions.setSessionExpanded(id, expanded: expanded, in: store) else {
                return ControlResponse(ok: false, error: "session has no companions")
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }
}
