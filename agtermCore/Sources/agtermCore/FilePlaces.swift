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

    private struct Entry: Codable {
        let root: String
        var place: Place
    }

    static let maxPlaces = 100
    private let file: URL
    private lazy var entries: [Entry] = load()
    private var saving: Task<Void, Never>?

    public init(directory: URL) { file = directory.appendingPathComponent("files.json") }

    public func place(of key: String) -> Place { entries.first { $0.root == key }?.place ?? Place() }

    /// change records one thing the user did. Two pages may show one repository, so each hands over only what it changed,
    /// never its whole state.
    public func change(_ key: String, _ change: (inout Place) -> Void) {
        let old = place(of: key)
        var place = old
        change(&place)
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
