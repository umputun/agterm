import Foundation
import agtermCore

/// StagedPageSource serves an image or pdf page's checked bytes through its scheme handler, so they never
/// travel as base64 text. Each load's bytes answer only that load's address, `/<segment>/<load>`, and are handed
/// over once.
@MainActor
final class StagedPageSource {
    private let pageID: UUID
    private let segment: String
    private var staged: (path: String, mimeType: String, data: Data)?

    init(pageID: UUID, segment: String) {
        self.pageID = pageID
        self.segment = segment
    }

    /// stage holds `data` for `load` in place of anything staged before and returns the address the page
    /// reads it from.
    func stage(_ data: Data, mimeType: String, load: Int) -> URL? {
        let path = "/\(segment)/\(load)"
        staged = (path, mimeType, data)
        return HtmlPageSchemeHandler.url(pageID: pageID, path: path)
    }

    /// clear drops bytes no request took, for a page that closed or failed.
    func clear() {
        staged = nil
    }

    /// source answers the staged address once and refuses any later request for it.
    nonisolated var source: HtmlPageSchemeHandler.Source {
        { @MainActor [weak self] path in
            guard let self, let file = staged, file.path == path else { throw URLError(.fileDoesNotExist) }
            staged = nil
            return HtmlPageResource(mimeType: file.mimeType, chunks: AsyncThrowingStream { continuation in
                continuation.yield(file.data)
                continuation.finish()
            })
        }
    }
}
