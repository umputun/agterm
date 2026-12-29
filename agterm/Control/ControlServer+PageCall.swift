import agtermCore
import Foundation

extension ControlServer {
    nonisolated static let maxPageCallReplyBytes = 1 << 20

    func callPage(_ call: PageCall) async -> PageCallOutcome {
        let id = call.pageID
        if let calls = HtmlOverlayRegistry.shared.existingWeb(id)?.calls {
            return await calls.call(call, deadline: pageCallDeadline)
        }
        if remotePagePlace(id) != nil {
            return .failure(.noService, OverlayCallError.remote)
        }
        if let overlay = localSessionPage(id), overlay.supportsPageCallsAndEvents {
            return .failure(.notReady, OverlayCallError.waitingForView)
        }
        return .failure(.noService, OverlayCallError.noService)
    }

    // the page bounds the handler's value; the envelope and its escaping can still pass the limit
    nonisolated static func boundedPageCallReply(_ response: ControlResponse) -> ControlResponse {
        let limit = ControlServer.maxPageCallReplyBytes
        guard let line = try? JSONEncoder().encode(response), line.count >= limit else { return response }
        return ControlResponse(ok: false, error: OverlayCallError.tooLarge(limit), code: .tooLarge)
    }
}
