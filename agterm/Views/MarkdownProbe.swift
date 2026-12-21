import Foundation
import agtermCore

/// MarkdownProbe reads a markdown file named by untrusted output, with the local pictures it references
/// embedded until the page's byte or pixel budget runs out; a picture left out renders as its alt text.
struct MarkdownProbe: Sendable {
    let markdown: String
    let embedding: MarkdownEmbedding
    var images: MarkdownPage.Embedded { embedding.embedded }

    static func load(path: String) -> Result<MarkdownProbe, MarkdownFile.Failure> {
        read(path: path).map { markdown in
            let references = MarkdownPage.imageReferences(in: MarkdownPage.frontmatter(markdown).body, folder: folder(of: path))
            return MarkdownProbe(markdown: markdown, embedding: embed(references))
        }
    }

    /// read is the file's text, held to the page's size and encoding checks.
    static func read(path: String) -> Result<String, MarkdownFile.Failure> {
        BoundedFile.read(path: path, maxBytes: MarkdownPage.maxBytes).mapError { MarkdownFile.Failure($0, path: path) }.flatMap { data in
            guard let markdown = String(data: data, encoding: .utf8) else { return .failure(.notText(path)) }
            return .success(markdown)
        }
    }

    static func folder(of path: String) -> String {
        URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    /// embed reads the pictures `references` name, under the page's budgets.
    static func embed(_ references: [MarkdownPage.Image]) -> MarkdownEmbedding {
        var embedding = MarkdownEmbedding()
        for image in references {
            guard let room = embedding.room(for: image) else { continue }
            embedding.add(image, try? ImageProbe.load(path: image.path, maxBytes: room).get())
        }
        return embedding
    }
}

/// MarkdownEmbedding collects the pictures one markdown page embeds under its file, byte and pixel budgets, whichever
/// Mac the bytes were read on: each file once, and every reference naming it pointed at that one copy.
struct MarkdownEmbedding: Sendable {
    /// Picture is one embedded file's checked bytes and their type.
    struct Picture: Sendable {
        let mimeType: String
        let data: Data
    }

    private(set) var pictures: [Picture] = []
    /// references maps each reference as written, percent-decoded, to its picture in `pictures`.
    private(set) var references: [String: Int] = [:]
    private var read: [String: Int?] = [:]
    private var bytes = 0
    private var pixels = 0

    /// room is how many bytes reading `image` may take, nil when it needs no read: a file already read, whose
    /// reference is recorded here, or a spent budget.
    mutating func room(for image: MarkdownPage.Image) -> Int? {
        if let known = read[image.path] {
            if let known { references[image.reference] = known }
            return nil
        }
        guard read.count < MarkdownPage.maxImages, bytes < MarkdownPage.maxImageBytes,
              pixels < MarkdownPage.maxImagePixels else { return nil }
        return MarkdownPage.maxImageBytes - bytes
    }

    /// add records what reading `image` gave: a probed picture still inside the pixel budget is embedded, and
    /// anything else, a failed read included, leaves the reference to its alt text.
    mutating func add(_ image: MarkdownPage.Image, _ picture: (ImageProbe, Data)?) {
        guard let (probe, data) = picture, pixels + probe.pixelWidth * probe.pixelHeight <= MarkdownPage.maxImagePixels else {
            read[image.path] = .some(nil)
            return
        }
        bytes += data.count
        pixels += probe.pixelWidth * probe.pixelHeight
        pictures.append(Picture(mimeType: probe.mimeType, data: data))
        read[image.path] = pictures.count - 1
        references[image.reference] = pictures.count - 1
    }

    /// embedded is the pictures as the web renderer takes them, each file a data URI once.
    var embedded: MarkdownPage.Embedded {
        MarkdownPage.Embedded(uris: pictures.map { "data:\($0.mimeType);base64,\($0.data.base64EncodedString())" },
                              references: references)
    }
}
