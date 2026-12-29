import Foundation
import agtermCore

/// TextPageReads is where a text page's text comes from: a file on this Mac, or the Mac that opened a replica.
struct TextPageReads {
    let text: @MainActor () async -> Result<String, HtmlReplicaLink.ReadFailure>
    let log: LogFollower.Reader

    static func local(_ path: String) -> TextPageReads {
        TextPageReads(text: {
            await Task.detached(priority: .userInitiated) { TextProbe.load(path: path) }.value
                .mapError { HtmlReplicaLink.ReadFailure(message: $0.description) }
        }, log: LogFollower.fileReader)
    }

    // the origin already judged the file, but the bytes are judged again here as a local file's would be, since it can
    // change between the origin's check and this fetch; a log end arrives raw and is cut into lines here, so a log over
    // the text cap still opens
    static func replica(_ path: String, link: HtmlReplicaLink, revision: HtmlReplicaRevision) -> TextPageReads {
        let logTail = link.logTail
        let text: @MainActor () async -> Result<String, HtmlReplicaLink.ReadFailure> = {
            let fetched = await link.read(path, revision: revision, limit: TextPage.maxBytes,
                                          local: (TextProbe.Failure.tooLarge(path).description, TextProbe.Failure.unreadable(path).description))
            guard case .success(let data) = fetched else { return fetched.map { _ in "" } }
            return await Task.detached(priority: .userInitiated) {
                TextProbe.text(data, path: path).mapError { HtmlReplicaLink.ReadFailure(message: $0.description) }
            }.value
        }
        // a read cancelled by a hide is no answer about the file, so it never marks the page waiting
        return TextPageReads(text: text, log: { _, tail, stamp in
            do {
                guard let read = try await logTail(stamp) else { return .success(nil) }
                return .success(TextProbe.LogRead(read, tail: tail))
            } catch is CancellationError {
                return .success(nil)
            } catch {
                return .failure(.unreadable(path))
            }
        })
    }

    /// pictures are those a folder review keeps for the markdown copy at `content`.
    static func pictures(beside content: String, link: HtmlReplicaLink?, revision: HtmlReplicaRevision) async -> [String: Data] {
        let path = ReviewFiles.pictures(beside: content)
        let data: Data? = if let link {
            try? await link.read(path, revision: revision, limit: 2 * MarkdownPage.maxImageBytes, local: ("", "")).get()
        } else {
            await Task.detached { try? Data(contentsOf: URL(fileURLWithPath: path)) }.value
        }
        return data.flatMap { try? JSONDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }
}
