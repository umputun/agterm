import agtermCore
import UIKit
import UniformTypeIdentifiers

/// ClipboardImage is the first image on a clipboard, read only once `load` is called.
@MainActor
struct ClipboardImage {
    private let provider: NSItemProvider
    private let type: UTType

    init?(_ pasteboard: UIPasteboard) {
        for provider in pasteboard.itemProviders {
            let types = provider.registeredContentTypes
            // the forms Claude Code reads come first, so a photo offered as both HEIC and JPEG is not encoded again
            guard let type = [.png, .jpeg].first(where: types.contains) ?? types.first(where: { $0.conforms(to: .image) }) else { continue }
            self.provider = provider
            self.type = type
            return
        }
        return nil
    }

    func load() async -> PastedImage? {
        let (provider, type) = (provider, type)
        let data: Data? = await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(for: type) { data, _ in continuation.resume(returning: data) }
        }
        guard let data else { return nil }
        return await PastedImage.make(data, type: type)
    }
}

/// PastedImage is an image file ready to send to a host: PNG and JPEG as they were, anything else as JPEG.
struct PastedImage: Equatable, Sendable {
    let data: Data
    let name: String

    @concurrent static func make(_ data: Data, type: UTType, at date: Date = Date()) async -> PastedImage? {
        let name = PasteOffer.imageName(at: date)
        if type == .png { return PastedImage(data: data, name: name) }
        guard let jpeg = type == .jpeg ? data : UIImage(data: data)?.jpegData(compressionQuality: 0.9) else { return nil }
        return PastedImage(data: jpeg, name: (name as NSString).deletingPathExtension + ".jpg")
    }

    @concurrent func bundle() async throws -> Data {
        let file = try PasteBundle.temporaryFile(PasteBundle.entries(image: data, name: name))
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        return try Data(contentsOf: file)
    }
}
