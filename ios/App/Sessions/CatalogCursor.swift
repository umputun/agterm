import agtermCore
import Foundation

/// CatalogCursor follows one catalog subscription: the server's hello, its snapshot whole or in chunks, then each
/// revision after it. A gap, another epoch or a line it cannot read asks for a fresh subscription; a revision already
/// seen is dropped.
struct CatalogCursor {
    enum Outcome: Equatable {
        case none
        /// snapshot is a whole catalog taken into `snapshot`, replacing what was there.
        case snapshot
        /// changed is a revision applied to `snapshot`.
        case changed
        case reply(CatalogFrame)
        case resubscribe
        /// refused is final when the host cannot serve this phone, and not final for a Mac window that closed.
        case refused(String, final: Bool)
    }

    /// maxChunkBytes bounds a chunked snapshot while it is assembled.
    static let maxChunkBytes = 8 << 20

    private(set) var snapshot: CatalogSnapshot?
    private var helloEpoch: String?
    private var chunks = CatalogChunks()
    private var chunkBytes = 0

    /// refusal says why a catalog's versions cannot be shown here, as the Mac's remote window judges them.
    static func refusal(_ versions: CatalogVersions?, host: String) -> String? {
        guard let versions else { return "\(host) cannot serve its sessions; update agterm there or run agterm-server" }
        guard versions.catalog >= 1, versions.catalog <= CatalogCodec.version else {
            return "\(host) speaks catalog \(versions.catalog), this iPhone speaks catalog \(CatalogCodec.version)"
        }
        guard versions.protocolVersion >= 1 else {
            return "\(host) speaks presentation \(versions.protocolVersion), this iPhone speaks presentation \(PresentationCodec.version)"
        }
        return nil
    }

    mutating func reset() {
        self = CatalogCursor()
    }

    mutating func take(_ line: Data, host: String) -> Outcome {
        guard let frame = try? CatalogCodec.decode(line) else { return .resubscribe }
        return take(frame, host: host)
    }

    /// take follows one decoded frame, for a frame an all-windows stream unwrapped.
    mutating func take(_ frame: CatalogFrame, host: String) -> Outcome {
        switch frame {
        case .hello(let hello):
            if let refusal = Self.refusal(hello.versions, host: host) { return .refused(refusal, final: true) }
            helloEpoch = hello.epoch
            return .none
        case .snapshot(let snapshot):
            dropChunks()
            return adopt(snapshot)
        case .chunk(let index, let data):
            chunkBytes += data.utf8.count
            guard chunkBytes <= Self.maxChunkBytes, (try? chunks.add(index: index, data: data)) != nil else {
                dropChunks()
                return .resubscribe
            }
            return .none
        case .commit(let epoch, let rev, let count):
            chunkBytes = 0
            guard let snapshot = try? chunks.commit(epoch: epoch, rev: rev, chunks: count) else { return .resubscribe }
            return adopt(snapshot)
        case .delta(let epoch, let rev, let change):
            let step = advance(epoch: epoch, rev: rev)
            guard step == .next else { return step == .gap ? .resubscribe : .none }
            snapshot?.apply(change)
            snapshot?.rev = rev
            return .changed
        case .unknown(_, let epoch?, let rev?):
            // a revision with no change for this viewer, such as a page row's, still moves the cursor
            let step = advance(epoch: epoch, rev: rev)
            guard step == .next else { return step == .gap ? .resubscribe : .none }
            snapshot?.rev = rev
            return .none
        case .unknown, .ack, .windows, .window:
            return .none
        case .ping:
            return .reply(.ack)
        case .refused(let reason, let final):
            return .refused(reason, final: final)
        }
    }

    private enum Step { case next, seen, gap }

    private func advance(epoch: String, rev: Int) -> Step {
        guard let snapshot else { return .seen }
        guard epoch == snapshot.epoch else { return .gap }
        if rev <= snapshot.rev { return .seen }
        return rev == snapshot.rev + 1 ? .next : .gap
    }

    private mutating func adopt(_ snapshot: CatalogSnapshot) -> Outcome {
        if let helloEpoch, helloEpoch != snapshot.epoch { return .resubscribe }
        self.snapshot = snapshot
        return .snapshot
    }

    private mutating func dropChunks() {
        chunks = CatalogChunks()
        chunkBytes = 0
    }
}
