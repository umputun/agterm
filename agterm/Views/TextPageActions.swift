import Foundation
import agtermCore

/// TextPageActions runs a control text action on the page a slot holds, for the Mac's store and the phone's page model
/// alike, so both answer with the same replies and refusals.
@MainActor
enum TextPageActions {
    /// run runs `action` on the page `slot` resolved to; `remote` is a slot the placement rule hands to the presenting
    /// Mac, and `bridge` finds the loaded page a step goes to.
    static func run(_ action: TextPageAction, slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>, remote: Bool,
                    sessionID id: UUID, sink: any HtmlPageSink, bridge: (UUID) -> TextPageBridge?) async -> ControlResponse {
        switch action {
        case .follow(let mode):
            switch HtmlOverlay.textLogPage(slot) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let page):
                let following = mode.desiredValue(current: page.logState?.following ?? false)
                sink.setTextLogFollowing(page.id, following: following)
                return reply(id, following ? "following" : "paused")
            }
        case .wrap(let mode):
            switch HtmlOverlay.textWrapPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let page):
                let wrapped = mode.desiredValue(current: page.textWrap)
                sink.setTextWrap(page.id, wrapped: wrapped)
                return reply(id, wrapped ? "wrapped" : "unwrapped")
            }
        case .expand(let mode):
            switch HtmlOverlay.textExpandPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let page):
                let expanded = mode.desiredValue(current: page.textExpand)
                sink.setTextExpand(page.id, expanded: expanded)
                return reply(id, expanded ? "expanded" : "collapsed")
            }
        case .search(let request):
            return await search(request, slot: slot, remote: remote, sessionID: id, sink: sink, bridge: bridge)
        case .changes(let forward):
            let page: HtmlOverlay
            switch HtmlOverlay.textChangesPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): page = found
            }
            guard let loaded = bridge(page.id) else { return ControlResponse(ok: false, error: TextChangesFailure.notLoaded.message) }
            switch await loaded.stepChange(forward: forward) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): return reply(id, "\(found.current) of \(found.count)")
            }
        case .files(let target):
            let page: HtmlOverlay
            switch HtmlOverlay.textChangesPage(slot, remote: remote) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): page = found
            }
            guard let loaded = bridge(page.id) else { return ControlResponse(ok: false, error: TextChangesFailure.notLoaded.message) }
            switch await loaded.goFile(target) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let found): return reply(id, "\(found.current) of \(found.count): \(found.path)")
            }
        }
    }

    private static func search(_ request: TextSearchRequest, slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>, remote: Bool,
                               sessionID id: UUID, sink: any HtmlPageSink, bridge: (UUID) -> TextPageBridge?) async -> ControlResponse {
        let page: HtmlOverlay
        switch HtmlOverlay.textSearchPage(slot, remote: remote) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let found): page = found
        }
        let forward: Bool
        switch request {
        case .query(let query):
            sink.setTextSearch(page.id, query: query)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        case .close:
            sink.setTextSearch(page.id, query: "")
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        case .next: forward = true
        case .previous: forward = false
        }
        guard let query = page.textSearch?.query else { return ControlResponse(ok: false, error: TextSearchFailure.noQuery.message) }
        guard let loaded = bridge(page.id) else { return ControlResponse(ok: false, error: TextSearchFailure.notLoaded.message) }
        switch await loaded.step(forward: forward, query: query, revision: page.searchRevision) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let found): return reply(id, "\(found.current) of \(found.matches)")
        }
    }

    private static func reply(_ id: UUID, _ text: String) -> ControlResponse {
        ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: text))
    }
}
