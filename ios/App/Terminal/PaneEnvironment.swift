import agtermCore
import Foundation

/// PaneAttach is what a pane session needs of its attach channel.
@MainActor
protocol PaneAttach: AnyObject {
    func send(_ data: Data)
    func resize(_ grid: PtyGrid)
    func close()
}

extension AttachLink: PaneAttach {}

/// CatalogLookup is what a catalog says of the session: its row, no row, or nothing known.
enum CatalogLookup {
    case found(CatalogSession)
    case missing
    case unknown
}

/// PaneEnvironment is the host connection a pane session runs over.
struct PaneEnvironment {
    /// attach opens a pane attach; its callbacks arrive on the main actor in order.
    var attach: @MainActor (_ argv: [String], _ grid: PtyGrid, _ output: @escaping @MainActor (Data) -> Void,
                            _ end: @escaping @MainActor (AttachEnd) -> Void) -> PaneAttach
    var transport: RemotePresentationTransport
    /// lookup reads the session's catalog row; `fresh` waits for a snapshot taken after the call.
    var lookup: @MainActor (_ fresh: Bool) async -> CatalogLookup
    var connected: @MainActor () -> Bool
    var sleep: RemoteCatalogClient.Sleep
    var now: @MainActor () -> Date = { Date() }
    /// shows tells the host which pane the phone shows, nil once it leaves, so the host keeps agent questions there;
    /// `acknowledged` reports whether the host's last answer for that pane did.
    var shows: @MainActor (_ pane: UUID?, _ acknowledged: @escaping @MainActor (Bool) -> Void) -> Void = { _, acknowledged in
        acknowledged(true)
    }
    /// presenceCleared waits for the host to answer every `shows(nil)` sent so far.
    var presenceCleared: @MainActor () async -> Void = {}
    /// pageHost serves handed-over pages' channels and forwards; nil refuses pages that need either.
    var pageHost: PageHost?
    /// keepsHostSize is read before each attach.
    var keepsHostSize: @MainActor () -> Bool = { false }
    /// hostGrid is nil when the read failed.
    var hostGrid: @MainActor (CatalogPane) async -> PtyGrid? = { _ in nil }
    var stage: @MainActor (PastedImage) async -> PasteStaging.Reply = { _ in PasteStaging.Reply() }
}
