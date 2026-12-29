#if !os(iOS)
import Foundation

/// FolderOwner answers a Files page on the machine its folder is on. It reads the opened folder and, for the top of a
/// checkout, the repository's other worktrees. For a folder review it reads the review's copies too, and lists those whose
/// file is gone. Every call blocks.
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
    private let files: ReviewFiles?
    private let reader = UUID()

    /// init takes the `files` of a folder review, nil for a Files page.
    init(folder: String, files: ReviewFiles? = nil) {
        self.folder = folder
        self.files = files
    }

    /// init is for the page of `source`, nil for one that shows no folder.
    @MainActor
    public convenience init?(_ source: HtmlSource) {
        guard let folder = source.folderRoot else { return nil }
        self.init(folder: folder, files: source.reviewID.flatMap { ReviewRegistry.shared.source($0)?.files })
    }

    deinit { files?.finish(reader) }

    public func answer(_ request: FolderRequest) -> FolderAnswer {
        switch request {
        case .open(let root): open(root ?? folder)
        case .list(let root, let scope, let known, let shown): list(root, scope, known, shown)
        case .find(let root, let path): find(root, path)
        case .file(let root, let path, let showsDiff): file(root, path, showsDiff)
        case .copy(let path, let reading): copy(path, reading)
        case .keeps(let reading): keeps(reading)
        }
    }

    /// content is the file at an absolute `path`, nil outside the folders the page has opened.
    func content(_ path: String) -> RemotePageResources.ContentResource? {
        if let copy = files?.resource(path) { return copy }
        let readers = state.withLock { $0.roots.values.map(\.reader) }
        return readers.lazy.compactMap { reader in FileTree.relative(path, to: reader.root).flatMap(reader.locate) }.first.flatMap(RemotePageResources.whole)
    }

    private func open(_ root: String) -> FolderAnswer {
        let reader = FileTreeReader(root: root)
        if root != folder, files != nil || !isWorktree(root) { return .failed(OverlayHtmlError.folderMissing(root)) }
        switch reader.place() {
        case .failure(let failure):
            // the copies are still there to answer on
            guard files != nil else { return .failed(failure.message) }
            return .opened(.init(root: root, isGit: false, worktrees: [], place: FolderPlace(root: root, key: root, prefix: "")))
        case .success(let place):
            state.withLock { $0.roots[root] = Root(reader: reader, place: place) }
            return .opened(.init(root: root, isGit: place.isGit, worktrees: files == nil && place.hasWorktrees ? reader.worktrees() : [],
                                 place: FolderPlace(root: root, key: place.key, prefix: place.prefix)))
        }
    }

    private func isWorktree(_ root: String) -> Bool {
        let opened = FileTreeReader(root: folder)
        guard let place = try? opened.place().get(), place.hasWorktrees else { return false }
        // a folder opened through a symlink is listed by its real path from another worktree
        let asked = FileTreeReader.resolved(root)
        return opened.worktrees().contains { FileTreeReader.resolved($0.path) == asked }
    }

    private func list(_ root: String, _ scope: FileTreeListing.Scope, _ version: Int?, _ shown: String?) -> FolderAnswer {
        let (known, reading) = state.withLock { state in
            state.readings += 1
            return (state.roots[root], state.readings)
        }
        let found: Root
        switch known.map(Result.success) ?? reviewed(root) {
        case .success(let root): found = root
        case .failure(let failure): return copiesAlone(failure.message)
        }
        let stamp = shown.flatMap(found.reader.locate).flatMap(BoundedFile.stamp)
        switch found.reader.list(found.place, scope) {
        case .failure(let failure): return copiesAlone(failure.message)
        case .success(let read):
            let listing = read.adding(gone(from: found.reader, besides: read))
            return state.withLock { state in
                var kept = state.roots[root] ?? found
                // a reading that ends after a later one is not the newest
                if reading > kept.newest {
                    kept.newest = reading
                    if kept.listing != listing { (kept.listing, kept.version) = (listing, reading) }
                    state.roots[root] = kept
                }
                return .listed(version: kept.version, listing: kept.version == version ? nil : kept.listing, stamp: stamp)
            }
        }
    }

    // a review opens on its copies when its folder could not be read, which is tried again with each listing
    private func reviewed(_ root: String) -> Result<Root, FileTreeReader.Failure> {
        guard files != nil, root == folder else { return .failure(.init(message: OverlayHtmlError.folderMissing(root))) }
        let reader = FileTreeReader(root: root)
        return reader.place().map { place in
            state.withLock { state in
                let found = state.roots[root] ?? Root(reader: reader, place: place)
                state.roots[root] = found
                return found
            }
        }
    }

    /// copiesAlone lists a review's copies when the folder itself cannot be read, `reason` being why. The version is 0, so a
    /// page that has a real listing keeps it.
    private func copiesAlone(_ reason: String) -> FolderAnswer {
        guard let files else { return .failed(reason) }
        let entries = files.copies.map { FileTreeListing.Entry(path: $0.path, mark: .deleted) }
        return .listed(version: 0, listing: FileTreeListing(entries: entries, isGit: false, note: reason), stamp: nil)
    }

    // the copies whose file is not in the folder any more
    private func gone(from reader: FileTreeReader, besides listing: FileTreeListing) -> [FileTreeListing.Entry] {
        guard let copies = files?.copies, !copies.isEmpty else { return [] }
        let listed = Set(listing.entries.map(\.path))
        return copies.filter { !listed.contains($0.path) && reader.locate($0.path).flatMap(BoundedFile.stamp) == nil }
            .map { FileTreeListing.Entry(path: $0.path, mark: .deleted) }
    }

    private func find(_ root: String, _ path: String) -> FolderAnswer {
        let copy = files?.copy(path).map { FileTreeListing.Entry(path: $0.path, mark: .deleted) }
        guard let found = state.withLock({ $0.roots[root] }) else {
            return files == nil ? .failed(OverlayHtmlError.folderMissing(root)) : .found(copy)
        }
        guard found.reader.locate(path) != nil else { return .found(copy) }
        // a deleted file can have a folder in its place
        if let entry = found.listing?.entries.first(where: { $0.path == path && $0.mark != .deleted }) { return .found(entry) }
        let scope = FileTreeListing.Scope(open: Set(FileTree.parents(of: path)), ignored: true)
        return .found((try? found.reader.list(found.place, scope).get()).flatMap { FileTree.Nodes($0).entry(path) } ?? copy)
    }

    /// keeps tells the review what the page needs of its versions.
    func keeps(_ reading: ReviewReading) -> FolderAnswer {
        guard let files else { return .failed(OverlayHtmlError.noFolderReview) }
        files.take(reading, by: reader)
        return .kept(refusal: reading.editing.flatMap(files.refusal))
    }

    private func copy(_ path: String, _ reading: ReviewReading) -> FolderAnswer {
        guard let files else { return .failed(OverlayHtmlError.noFolderReview) }
        files.take(reading, by: reader)
        func answer(_ file: ReviewFile, _ stamp: BoundedFile.FileStamp?) -> FolderAnswer {
            .copied(.init(file: file, isCopy: files.copy(path)?.version == file.version, refusal: files.refusal(of: file.version), stamp: stamp))
        }
        if let known = files.known(path, by: reader) { return answer(known, nil) }
        guard let located = FileTreeReader(root: folder).locate(path) else { return .failed(OverlayHtmlError.notInFolder(path)) }
        let stamp = BoundedFile.stamp(path: located)
        guard stamp != nil else { return .failed("\(path) cannot be read") }
        do {
            guard let file = try files.read(path, at: located, root: folder, for: reading.number, by: reader) else { return .failed(PageServeFrame.cancelled) }
            return answer(file, stamp)
        } catch {
            return .failed("\(path) could not be copied: \(error.localizedDescription)")
        }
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
#else
/// FolderOwner is never made on the phone, which has no git to read a folder with.
final class FolderOwner: Sendable {
    init?(_: HtmlSource) { return nil }
    func answer(_: FolderRequest) -> FolderAnswer { .failed("no folders here") }
    func content(_: String) -> RemotePageResources.ContentResource? { nil }
    func keeps(_: ReviewReading) -> FolderAnswer { .failed("no folders here") }
}
#endif
