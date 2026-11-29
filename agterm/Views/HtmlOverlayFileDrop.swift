import AppKit
import agtermCore

/// HtmlOverlayFiles is what one drop or paste hands an accepting page: paths valid where its bridge runs, and for a
/// drop the viewport point it landed on, in CSS pixels.
struct HtmlOverlayFiles: Equatable {
    enum Kind: String {
        case drop, paste
    }

    let paths: [String]
    let kind: Kind
    let point: CGPoint?
}

/// HtmlOverlayFileDrop takes the drops and pastes of one page opened with `--accept-files`: files and images become
/// paths, and their contents never reach the page.
@MainActor
final class HtmlOverlayFileDrop {
    /// copy places `offer` where the page's bridge runs: the origin of session `row` when `viaOrigin`, else this Mac.
    static var copy: @MainActor (_ offer: PasteOffer, _ row: UUID, _ viaOrigin: Bool) async -> Result<[String], PasteFailure> = { _, _, _ in
        .failure(PasteFailure("paste is not available yet"))
    }
    static var refuse: @MainActor (_ reason: String, _ row: UUID) -> Void = { _, _ in NSSound.beep() }

    var deliver: (HtmlOverlayFiles) -> Void = { _ in }
    private let pageID: UUID
    private weak var store: AppStore?
    private let viaOrigin: Bool

    init(pageID: UUID, store: AppStore, viaOrigin: Bool) {
        self.pageID = pageID
        self.store = store
        self.viaOrigin = viaOrigin
    }

    /// admits follows the pane rule without reading image data, so it can answer every drag hover.
    static func admits(_ pasteboard: NSPasteboard) -> Bool {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).filter { !PasteOffer.urlText($0).isEmpty }
        if !urls.isEmpty { return urls.contains(where: \.isFileURL) }
        if pasteboard.string(forType: .string).map({ !$0.isEmpty }) == true { return false }
        return pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    /// take answers whether the gesture is accepted; its paths reach `deliver` only once the copy answers.
    func take(_ offer: PasteOffer, kind: HtmlOverlayFiles.Kind, point: CGPoint?) -> Bool {
        switch offer.action {
        case .urls where !offer.fileURLs.isEmpty, .image: break
        default:
            NSSound.beep()
            return false
        }
        guard let row = store?.htmlOverlaySlot(pageID)?.session.id else { return false }
        let viaOrigin = viaOrigin
        Task {
            switch await Self.copy(offer, row, viaOrigin) {
            case .success(let paths): deliver(HtmlOverlayFiles(paths: paths, kind: kind, point: point))
            case .failure(let failure): Self.refuse(failure.reason, row)
            }
        }
        return true
    }
}
