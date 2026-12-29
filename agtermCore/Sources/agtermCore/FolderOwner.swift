#if !os(iOS)
import Foundation

/// FolderOwner answers a Files page on the machine its folder is on. It reads the opened folder and, for the top of a
/// checkout, the repository's other worktrees. Every call blocks.
public final class FolderOwner: Sendable {
    private struct Root {
        let reader: FileTreeReader
        let place: FileTreeReader.Place
        var listing: FileTreeListing?
        /// version is the reading `listing` last changed in, newest the latest one that ended.
        var version = 0
        var newest = 0
    }

    private struct State {
        var roots: [String: Root] = [:]
        var readings = 0
    }

    private let folder: String
    private let state = Locked(State())

    public init(folder: String) { self.folder = folder }

    public func answer(_ request: FolderRequest) -> FolderAnswer {
        switch request {
        case .open(let root): open(root ?? folder)
        case .list(let root, let scope, let known, let shown): list(root, scope, known, shown)
        case .find(let root, let path): find(root, path)
        case .file(let root, let path, let showsDiff): file(root, path, showsDiff)
        }
    }

    /// content is the file at an absolute `path`, nil outside the folders the page has opened.
    func content(_ path: String) -> RemotePageResources.ContentResource? {
        let readers = state.withLock { $0.roots.values.map(\.reader) }
        return readers.lazy.compactMap { reader in FileTree.relative(path, to: reader.root).flatMap(reader.locate) }.first.flatMap(RemotePageResources.whole)
    }

    private func open(_ root: String) -> FolderAnswer {
        let reader = FileTreeReader(root: root)
        if root != folder, !isWorktree(root) { return .failed(OverlayHtmlError.folderMissing(root)) }
        switch reader.place() {
        case .failure(let failure): return .failed(failure.message)
        case .success(let place):
            state.withLock { $0.roots[root] = Root(reader: reader, place: place) }
            return .opened(.init(root: root, isGit: place.isGit, worktrees: place.hasWorktrees ? reader.worktrees() : [],
                                 place: FolderPlace(root: root, key: place.key, prefix: place.prefix)))
        }
    }

    private func isWorktree(_ root: String) -> Bool {
        let opened = FileTreeReader(root: folder)
        guard let place = try? opened.place().get(), place.hasWorktrees else { return false }
        return opened.worktrees().contains { $0.path == root }
    }

    private func list(_ root: String, _ scope: FileTreeListing.Scope, _ known: Int?, _ shown: String?) -> FolderAnswer {
        let (found, reading) = state.withLock { state in
            state.readings += 1
            return (state.roots[root], state.readings)
        }
        guard let found else { return .failed(OverlayHtmlError.folderMissing(root)) }
        let stamp = shown.flatMap(found.reader.locate).flatMap(BoundedFile.stamp)
        switch found.reader.list(found.place, scope) {
        case .failure(let failure): return .failed(failure.message)
        case .success(let listing):
            return state.withLock { state in
                var kept = state.roots[root] ?? found
                // a reading that ends after a later one is not the newest
                if reading > kept.newest {
                    kept.newest = reading
                    if kept.listing != listing { (kept.listing, kept.version) = (listing, reading) }
                    state.roots[root] = kept
                }
                return .listed(version: kept.version, listing: kept.version == known ? nil : kept.listing, stamp: stamp)
            }
        }
    }

    private func find(_ root: String, _ path: String) -> FolderAnswer {
        guard let found = state.withLock({ $0.roots[root] }) else { return .failed(OverlayHtmlError.folderMissing(root)) }
        guard found.reader.locate(path) != nil else { return .found(nil) }
        if let entry = found.listing?.entries.first(where: { $0.path == path }) { return .found(entry) }
        let scope = FileTreeListing.Scope(open: Set(FileTree.parents(of: path)), ignored: true)
        return .found((try? found.reader.list(found.place, scope).get()).flatMap { FileTree.Nodes($0).entry(path) })
    }

    private func file(_ root: String, _ path: String, _ showsDiff: Bool) -> FolderAnswer {
        guard let found = state.withLock({ $0.roots[root] }) else { return .failed(OverlayHtmlError.folderMissing(root)) }
        let file = found.reader.locate(path), stamp = file.flatMap(BoundedFile.stamp)
        guard showsDiff else { return .file(.init(path: file, stamp: stamp, changes: nil, entry: nil, base: nil)) }
        let entry = found.listing?.entries.first { $0.path == path }, base = found.listing?.base
        return .file(.init(path: file, stamp: stamp, changes: entry?.kind == .file ? entry.map { found.reader.changes(of: $0, since: base) } : nil,
                           entry: entry, base: base))
    }
}
#endif
