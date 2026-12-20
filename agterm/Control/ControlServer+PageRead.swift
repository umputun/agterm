import Foundation
import agtermCore

extension ControlServer {
    /// readSessionOverlayPage reads the file or URL page this Mac renders in the addressed slot. A page another Mac
    /// or the phone shows for this session is refused, never relayed: it renders with that device's logins.
    func readSessionOverlayPage(_ target: String?, window: String?, pane: OverlayPane?,
                                visibleText: Bool) async -> ControlResponse {
        let store: AppStore, id: UUID
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        if store.session(withID: id)?.remoteOverlays.slot(pane)?.page != nil {
            return ControlResponse(ok: false, error: OverlayHtmlError.pageElsewhere)
        }
        let page: HtmlOverlay
        switch store.htmlOverlay(id, pane: pane) {
        case .success(let found): page = found
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        }
        guard [.file, .url].contains(page.source.kind) else { return ControlResponse(ok: false, error: OverlayHtmlError.pageKind) }
        switch page.loadState {
        case .loaded: break
        case .loading: return ControlResponse(ok: false, error: OverlayHtmlError.pageNotLoaded)
        case .failed: return ControlResponse(ok: false, error: OverlayHtmlError.pageFailed(page.loadError))
        }
        guard let view = HtmlOverlayRegistry.shared.existingWeb(page.id) else {
            return ControlResponse(ok: false, error: OverlayHtmlError.notRealized)
        }
        switch await view.readDocument(visibleText: visibleText) {
        case .read(let document):
            var result = ControlResult(id: id.uuidString)
            result.document = document
            return ControlResponse(ok: true, result: result)
        case .tooLarge(let bytes): return ControlResponse(ok: false, error: OverlayHtmlError.pageTooLarge(bytes, text: visibleText))
        case .noAnswer: return ControlResponse(ok: false, error: OverlayHtmlError.pageNoAnswer)
        case .failed: return ControlResponse(ok: false, error: OverlayHtmlError.pageUnreadable)
        }
    }
}
