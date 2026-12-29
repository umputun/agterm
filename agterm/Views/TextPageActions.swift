import Foundation
import agtermCore

/// TextPageSteps is a loaded text page's one-shot moves, whichever renderer draws it. Each answers what the page reached,
/// which the model takes before the answer, so state read right after never lags the page.
@MainActor
protocol TextPageSteps: AnyObject {
    /// step moves to the next or previous match of `query`, applying it first when the page holds an older revision.
    func step(forward: Bool, query: String, revision: Int) async -> Result<(matches: Int, current: Int), TextSearchFailure>
    /// stepChange moves a diff page to its next or previous change.
    func stepChange(forward: Bool) async -> Result<TextChanges, TextChangesFailure>
    /// goFile shows a diff page's file or a markdown page's heading, `target` being its number from 1 or its path or
    /// heading text as the page lists it; a number wins, and of equal names the first.
    func goFile(_ target: String) async -> Result<TextFiles, TextChangesFailure>
    /// hideSearch hides the page's Find for a control close, which an already empty query leaves unchanged.
    func hideSearch()
}

/// FolderPageSteps is what control does on a Files page; each answers once the page is there.
@MainActor
protocol FolderPageSteps: AnyObject {
    /// openFile picks the file or folder at `path` in the tree, or says why it cannot.
    func openFile(_ path: String) async -> String?
    /// diff shows the picked file's changes or the file itself, and answers which.
    func diff(_ mode: ControlToggleMode) async -> Result<Bool, FolderPageFailure>
}

struct FolderPageFailure: Error {
    let message: String
}

/// TextPageActions runs a control text action on the page a slot holds, for the Mac's store and the phone's page model
/// alike, so both answer with the same replies and refusals.
@MainActor
struct TextPageActions {
    let slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>
    /// remote marks a slot the placement rule hands to the presenting Mac.
    let remote: Bool
    /// markdown says the renderer searches a markdown page and lists its headings.
    let markdown: Bool
    let sessionID: UUID
    let sink: any HtmlPageSink
    /// folder finds a loaded Files page.
    var folder: (UUID) -> (any FolderPageSteps)? = { _ in nil }
    /// steps finds the loaded page a step goes to.
    let steps: (UUID) -> (any TextPageSteps)?

    func run(_ action: TextPageAction) async -> ControlResponse {
        switch action {
        case .follow(let mode):
            switch HtmlOverlay.textLogPage(slot) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let page):
                let following = mode.desiredValue(current: page.logState?.following ?? false)
                sink.setTextLogFollowing(page.id, following: following)
                return reply(following ? "following" : "paused")
            }
        case .wrap(let mode):
            switch HtmlOverlay.textWrapPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let page):
                let wrapped = mode.desiredValue(current: page.textWrap)
                sink.setTextWrap(page.id, wrapped: wrapped)
                return reply(wrapped ? "wrapped" : "unwrapped")
            }
        case .expand(let mode):
            switch HtmlOverlay.textExpandPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let page):
                let expanded = mode.desiredValue(current: page.textExpand)
                sink.setTextExpand(page.id, expanded: expanded)
                return reply(expanded ? "expanded" : "collapsed")
            }
        case .search(let request):
            return await search(request)
        case .changes(let forward):
            let page: HtmlOverlay
            switch HtmlOverlay.textChangesPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): page = found
            }
            guard let loaded = steps(page.id) else { return ControlResponse(ok: false, error: TextChangesFailure.notLoaded.message) }
            switch await loaded.stepChange(forward: forward) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): return reply("\(found.current) of \(found.count)")
            }
        case .files(let target):
            let page: HtmlOverlay
            switch HtmlOverlay.textFilesPage(slot, remote: remote, markdown: markdown) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): page = found
            }
            guard let loaded = steps(page.id) else { return ControlResponse(ok: false, error: TextChangesFailure.notLoaded.message) }
            switch await loaded.goFile(target) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): return reply("\(found.current) of \(found.count): \(found.path)")
            }
        case .openFile(let path):
            return await onFolder { page in await page.openFile(path).map { .failure(FolderPageFailure(message: $0)) } ?? .success(path) }
        case .diff(let mode):
            return await onFolder { page in await page.diff(mode).map { $0 ? "on" : "off" } }
        }
    }

    private func onFolder(_ run: (any FolderPageSteps) async -> Result<String, FolderPageFailure>) async -> ControlResponse {
        switch slot {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let page):
            guard page.source.folderRoot != nil else { return ControlResponse(ok: false, error: OverlayHtmlError.notFolder) }
            guard let loaded = folder(page.id) else { return ControlResponse(ok: false, error: OverlayHtmlError.notRealized) }
            switch await run(loaded) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let text): return reply(text)
            }
        }
    }

    private func search(_ request: TextSearchRequest) async -> ControlResponse {
        let page: HtmlOverlay
        switch HtmlOverlay.textSearchPage(slot, remote: remote, markdown: markdown) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let found): page = found
        }
        let forward: Bool
        switch request {
        case .query(let query):
            sink.setTextSearch(page.id, query: query)
            return ControlResponse(ok: true, result: ControlResult(id: sessionID.uuidString))
        case .close:
            sink.setTextSearch(page.id, query: "")
            steps(page.id)?.hideSearch()
            return ControlResponse(ok: true, result: ControlResult(id: sessionID.uuidString))
        case .next: forward = true
        case .previous: forward = false
        }
        guard let query = page.textSearch?.query else { return ControlResponse(ok: false, error: TextSearchFailure.noQuery.message) }
        guard let loaded = steps(page.id) else { return ControlResponse(ok: false, error: TextSearchFailure.notLoaded.message) }
        switch await loaded.step(forward: forward, query: query, revision: page.searchRevision) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let found): return reply("\(found.current) of \(found.matches)")
        }
    }

    private func reply(_ text: String) -> ControlResponse {
        ControlResponse(ok: true, result: ControlResult(id: sessionID.uuidString, text: text))
    }
}
