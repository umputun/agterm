/// MarkdownHistory is a native markdown page's Back and Forward list of paths and scroll positions. It holds no
/// document: moving to another one reads it again through the page's grant.
public struct MarkdownHistory: Sendable {
    /// Entry is one visited place: the file, the heading it was opened at, and once left, the first character the view
    /// showed, counted in the full text, with the sections open then.
    public struct Entry: Equatable, Sendable {
        public var path: String
        public var fragment: String?
        public var top: Int?
        public var open: Set<Int>?

        public init(path: String, fragment: String? = nil) {
            self.path = path
            self.fragment = fragment
        }
    }

    /// Commit is how a shown document changes the list: a new entry dropping everything forward, the current entry
    /// read again, or a move to another entry.
    public enum Commit: Equatable, Sendable {
        case push, replace, move(Int)
    }

    /// entries are the visited places, oldest first.
    public private(set) var entries: [Entry] = []
    /// index is the shown entry's place in `entries`, -1 while there is none.
    public private(set) var index = -1

    public init() {}

    /// current is the shown entry, nil before the first one is committed.
    public var current: Entry? { entries.indices.contains(index) ? entries[index] : nil }
    /// canGoBack is whether an older entry is left.
    public var canGoBack: Bool { index > 0 }
    /// canGoForward is whether a newer entry is left.
    public var canGoForward: Bool { index + 1 < entries.count }

    /// remember records where the view stands on the current entry before it leaves.
    public mutating func remember(top: Int, open: Set<Int>) {
        guard entries.indices.contains(index) else { return }
        entries[index].top = top
        entries[index].open = open
    }

    /// commit makes `entry` the current one, a move ignoring it for the entry already there.
    public mutating func commit(_ entry: Entry, _ commit: Commit) {
        switch commit {
        case .push:
            entries = Array(entries.prefix(index + 1)) + [entry]
            index = entries.count - 1
        case .replace:
            guard entries.indices.contains(index) else { return self.commit(entry, .push) }
            entries[index] = entry
        case .move(let to):
            guard entries.indices.contains(to) else { return }
            index = to
        }
    }
}
