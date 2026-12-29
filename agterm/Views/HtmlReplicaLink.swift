import Foundation
import agtermCore

/// HtmlReplicaRevision is the load a replica page shows, read when its file answers arrive.
@MainActor
final class HtmlReplicaRevision {
    var value = 0
}

/// HtmlReplicaLink is how a page shown for another Mac reaches that Mac: `fetch` its files, for the load
/// `HtmlReplicaRevision` names, `bridge` a file page's requests, answered with the reply JSON text that Mac sent, and
/// `logTail` a log page's end, nil while the file keeps the given stamp.
struct HtmlReplicaLink {
    /// ownPageCommandsLocal keeps a page's reload and navigation of itself on this Mac: a page companion's viewers each
    /// show their own copy, so those act on the copy that asked.
    var ownPageCommandsLocal = false
    /// review is the review the page shows, kept on the other machine.
    var review: ReviewReplica?
    let fetch: @MainActor @Sendable (_ path: String, _ revision: HtmlReplicaRevision) async throws -> HtmlPageResource
    let bridge: @MainActor @Sendable (_ request: Data) async throws -> String
    let logTail: @MainActor @Sendable (_ since: BoundedFile.FileStamp?) async throws -> BoundedFile.TailRead?
    /// folder asks about a Files page's folder.
    var folder: @MainActor @Sendable (_ request: FolderRequest) async throws -> FolderAnswer = { _ in throw PageServeClient.Failure.closed }

    /// over carries a page's files, bridge requests and log reads through `channel`.
    @MainActor static func over(_ channel: PageServeClient, ownPageCommandsLocal: Bool = false, review: ReviewReplica? = nil) -> HtmlReplicaLink {
        HtmlReplicaLink(
            ownPageCommandsLocal: ownPageCommandsLocal, review: review,
            fetch: { [weak channel] path, revision in
                guard let channel else { throw PageServeClient.Failure.closed }
                let asked = revision.value
                return try await channel.fetch(path, current: { revision.value == asked })
            },
            bridge: { [weak channel] request in
                guard let channel else { throw PageServeClient.Failure.closed }
                return try await channel.bridge(request)
            },
            logTail: { [weak channel] stamp in
                guard let channel else { throw PageServeClient.Failure.closed }
                return try await channel.logTail(since: stamp)
            },
            folder: { [weak channel] request in
                guard let channel else { throw PageServeClient.Failure.closed }
                return try await channel.folder(request)
            })
    }

    /// ReadFailure is why `read` returned no bytes, worded for the page's error panel.
    struct ReadFailure: Error {
        let message: String
    }

    /// read collects one file of the other Mac. Reading stops once the bytes pass `limit`, and the dropped stream
    /// cancels the transfer there; a refusal keeps the reason the other Mac gave, and `local` words every other
    /// failure as the local probe would.
    @MainActor func read(_ path: String, revision: HtmlReplicaRevision, limit: Int,
                         local: (tooLarge: String, unreadable: String)) async -> Result<Data, ReadFailure> {
        var data = Data()
        do {
            let resource = try await fetch(path, revision)
            for try await chunk in resource.chunks {
                data.append(chunk)
                if data.count > limit { return .failure(ReadFailure(message: local.tooLarge)) }
            }
        } catch PageServeClient.Failure.refused(let reason) {
            return .failure(ReadFailure(message: "\(reason): \(path)"))
        } catch {
            return .failure(ReadFailure(message: local.unreadable))
        }
        return .success(data)
    }
}
