import Foundation
import agtermCore

extension ControlServer {
    /// openPdfLink shows a clicked PDF file once the off-main check accepts it, rechecking eligibility after it,
    /// since the session may have changed meanwhile.
    func openPdfLink(_ url: URL, session id: UUID, sizePercent: Int?, forward: Int? = nil,
                     completion: @escaping @MainActor (Bool) -> Void) {
        guard canShowLinkOverlay(session: id, forwarded: forward != nil) else { return completion(false) }
        let path = url.path(percentEncoded: false)
        Task { @MainActor [weak self] in
            let checked = await Task.detached(priority: .userInitiated) { PdfPage.check(path: path) }.value
            guard let self, case .success = checked, canShowLinkOverlay(session: id, forwarded: forward != nil),
                  forwardIsCurrent(forward), let store = library.store(forSession: id) else { return completion(false) }
            if forward == nil { releaseHiddenClickedPage(session: id, persistent: false) }
            guard store.session(withID: id)?.overlayHidden(nil) != true else { return completion(false) }
            let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: sizePercent,
                                                           backgroundColor: nil, page: .pdf(path: path), clicked: true,
                                                           forwardedTo: forward)
            completion(openHtmlOverlay(in: store, sessionID: id, page: .pdf(path: path), options: options).ok)
        }
    }
}
