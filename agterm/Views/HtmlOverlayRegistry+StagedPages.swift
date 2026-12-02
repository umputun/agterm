import Foundation
import agtermCore

extension HtmlOverlayPage {
    typealias ImageRead = Result<(mimeType: String, data: Data), ReplicaContentFailure>

    func loadImage(_ read: @escaping @MainActor () async -> ImageRead) {
        textLoad += 1
        let load = textLoad
        Task { @MainActor [weak self] in
            let image = await read()
            guard let self, textLoad == load else { return }
            switch image {
            case .failure(let failure): fail(failure.message)
            case .success(let image):
                guard let url = staged?.stage(image.data, mimeType: image.mimeType, load: load) else { return fail(OverlayHtmlError.remoteFile) }
                await show(ImagePage.html(src: url.absoluteString), load: load)
            }
        }
    }

    // WebKit's own PDF view shows the staged bytes as the main frame, so the page names its file only through pageURL
    func loadPdf(_ read: @escaping @MainActor () async -> Result<Data, ReplicaContentFailure>) {
        textLoad += 1
        let load = textLoad
        Task { @MainActor [weak self] in
            let pdf = await read()
            guard let self, textLoad == load else { return }
            switch pdf {
            case .failure(let failure): fail(failure.message)
            case .success(let data):
                guard let url = staged?.stage(data, mimeType: PdfPage.mimeType, load: load) else { return fail(OverlayHtmlError.remoteFile) }
                await show(load: load) { $0.load(URLRequest(url: url)) }
            }
        }
    }

    // the origin already judged the file, but the bytes are probed again here, since the channel checks no pixel count
    func replicaImage(_ path: String) async -> ImageRead {
        let fetched = await fetchReplica(path, limit: ImagePage.maxBytes,
                                         local: (ImageFile.Failure.tooLarge(path).description, ImageFile.Failure.unreadable(path).description))
        guard case .success(let data) = fetched else { return fetched.map { _ in ("", Data()) } }
        return await Task.detached(priority: .userInitiated) {
            ImageProbe.probe(data, path: path).map { ($0.mimeType, data) }.mapError { ReplicaContentFailure(message: $0.description) }
        }.value
    }

    // the origin already checked the signature, but the bytes are checked again here: the file can change after that check
    func replicaPdf(_ path: String) async -> Result<Data, ReplicaContentFailure> {
        let fetched = await fetchReplica(path, limit: PdfPage.maxBytes,
                                         local: (PdfPage.Failure.tooLarge(path).description, PdfPage.Failure.unreadable(path).description))
        guard case .success(let data) = fetched else { return fetched }
        return PdfPage.isPdf(data) ? .success(data) : .failure(ReplicaContentFailure(message: PdfPage.Failure.notPdf(path).description))
    }
}
