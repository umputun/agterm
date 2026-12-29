import Foundation

/// FilePlaces remembers where each repository's folder page was left: the open folders, the selected row and whether
/// ignored files show. One place serves all worktrees of a repository, with paths from the top of the checkout.
@MainActor
public final class FilePlaces {
    public struct Place: Codable, Equatable, Sendable {
        public var open: Set<String> = []
        public var selected: String?
        public var ignored = false

        public init() {}

        /// below is the place as a page opened on the folder `prefix` of the checkout sees it.
        public func below(_ prefix: String) -> Place {
            func inside(_ path: String) -> String? { path.hasPrefix(prefix) && path != prefix ? String(path.dropFirst(prefix.count)) : nil }
            var place = self
            place.open = Set(open.compactMap(inside))
            place.selected = selected.flatMap(inside)
            return place
        }
    }

    /// Change is one thing the user did, with paths as his page sees them. Two pages may show one repository, so each hands
    /// over only what it changed, never its whole state.
    public struct Change: Codable, Equatable, Sendable {
        var opened: Set<String> = []
        var closed: Set<String> = []
        var selected: String?
        var ignored: Bool?

        public init(opened: Set<String> = [], closed: Set<String> = [], selected: String? = nil, ignored: Bool? = nil) {
            self.opened = opened
            self.closed = closed
            self.selected = selected
            self.ignored = ignored
        }

        /// then is this change with a later one made after it.
        public func then(_ later: Change) -> Change {
            Change(opened: opened.subtracting(later.closed).union(later.opened), closed: closed.subtracting(later.opened).union(later.closed),
                   selected: later.selected ?? selected, ignored: later.ignored ?? ignored)
        }
    }

    private struct Entry: Codable {
        let root: String
        var place: Place
    }

    /// shared is this app's or server's, nil until it names its state directory.
    public static var shared: FilePlaces?
    static let maxPlaces = 100
    private let file: URL
    private lazy var entries: [Entry] = load()
    private var saving: Task<Void, Never>?

    public init(directory: URL) { file = directory.appendingPathComponent("files.json") }

    public func place(of key: String) -> Place { entries.first { $0.root == key }?.place ?? Place() }

    /// take records what the user changed under `folder`.
    public func take(_ change: Change, at folder: FolderPlace) {
        let key = folder.key, old = place(of: key)
        var place = old
        place.open.formUnion(change.opened.map { folder.prefix + $0 })
        place.open.subtract(change.closed.map { folder.prefix + $0 })
        if let selected = change.selected { place.selected = folder.prefix + selected }
        if let ignored = change.ignored { place.ignored = ignored }
        guard place != old else { return }
        entries.removeAll { $0.root == key }
        entries.insert(Entry(root: key, place: place), at: 0)
        entries.removeLast(max(0, entries.count - Self.maxPlaces))
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.save() }
        }
    }

    public func save() {
        guard saving != nil else { return }
        saving?.cancel()
        saving = nil
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: file, options: .atomic)
        } catch {
            NSLog("agterm: cannot save %@: %@", file.path, String(describing: error))
        }
    }

    // a damaged file only loses the places, and the next save replaces it
    private func load() -> [Entry] {
        (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))) ?? []
    }
}
