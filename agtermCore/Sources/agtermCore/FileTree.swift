import Foundation

/// FileTreeListing is what a folder held when it was read, every path relative to it.
public struct FileTreeListing: Codable, Equatable, Sendable {
    /// Base is the commit everything in the folder is compared with: where the branch left the main one.
    public struct Base: Codable, Equatable, Sendable {
        /// commit is nil in a repository with no commits yet, where every file is new.
        public let commit: String?
        /// main is the main branch's name, nil when it is not known and `commit` is the last one.
        public let main: String?

        public var text: String { main.map { "since \($0)" } ?? (commit == nil ? "no commits yet" : "since the last commit") }
    }

    /// Mark is what git says of a file that differs from the `Base`.
    public enum Mark: String, Codable, Sendable {
        case modified = "M", added = "A", deleted = "D", renamed = "R", untracked = "U", conflict = "!"
    }

    /// Kind tells a repository of its own, which is listed as one entry and never read into, from a folder.
    public enum Kind: String, Codable, Sendable { case file, folder, repository }

    public struct Entry: Codable, Equatable, Sendable {
        public let path: String
        public let kind: Kind
        public let mark: Mark?
        /// from is a renamed file's old path.
        public let from: String?
        /// isIgnored is a file or folder git is told to leave out.
        public let isIgnored: Bool

        public init(path: String, kind: Kind = .file, mark: Mark? = nil, from: String? = nil, isIgnored: Bool = false) {
            self.path = path
            self.kind = kind
            self.mark = mark
            self.from = from
            self.isIgnored = isIgnored
        }

        /// refusal is why there is nothing of the entry to show, nil for a file on disk.
        public var refusal: String? {
            if kind == .repository { return "A repository of its own, not part of this one" }
            return mark == .deleted ? "Deleted" : nil
        }
    }

    /// Scope is what a listing takes in.
    public struct Scope: Codable, Equatable, Sendable {
        /// open are the folders to read where only opened ones are: outside git, and in an ignored folder.
        public let open: Set<String>
        /// whole reads everything below the root outside git, for the filter.
        public let whole: Bool
        public let ignored: Bool

        public init(open: Set<String>, whole: Bool = false, ignored: Bool = false) {
            self.open = open
            self.whole = whole
            self.ignored = ignored
        }
    }

    /// Worktree is one checkout of the root's repository.
    public struct Worktree: Codable, Equatable, Sendable {
        public let path: String
        /// branch is nil for a detached head.
        public let branch: String?
        public let isMain: Bool
    }

    public let entries: [Entry]
    /// branch is the one checked out, nil outside git and on a detached head.
    public let branch: String?
    /// base is nil outside git, and when git could not compare.
    public let base: Base?
    /// isGit is false for a folder read level by level, where only the opened folders are known.
    public let isGit: Bool
    /// note says what the listing lacks.
    public let note: String?

    public init(entries: [Entry], branch: String? = nil, base: Base? = nil, isGit: Bool, note: String? = nil) {
        self.entries = entries
        self.branch = branch
        self.base = base
        self.isGit = isGit
        self.note = note
    }

    func adding(_ more: [Entry]) -> FileTreeListing {
        more.isEmpty ? self : FileTreeListing(entries: entries + more, branch: branch, base: base, isGit: isGit, note: note)
    }
}

/// FileTree is a folder page's tree: the listing under the open folders, the filter and the selected row.
public struct FileTree: Sendable {
    public struct Row: Equatable, Identifiable, Sendable {
        public let path: String
        public let depth: Int
        public let kind: FileTreeListing.Kind
        public let isOpen: Bool
        public let mark: FileTreeListing.Mark?
        /// holdsMark is a folder with a marked file somewhere in it.
        public let holdsMark: Bool
        public let isIgnored: Bool

        public var id: String { path }
        /// name is shown as text, so a character that would move or hide the rest of the line is spelled out.
        public var name: String { FileTree.shown((path as NSString).lastPathComponent) }
    }

    /// Nodes is a listing arranged by folder, built apart from the tree since a large one takes a while.
    public struct Nodes: Sendable {
        fileprivate let children: [String: [FileTreeListing.Entry]]
        fileprivate let marked: Set<String>
        fileprivate let files: [FileTreeListing.Entry]
        fileprivate let isGit: Bool

        public init(_ listing: FileTreeListing) {
            var folders: Set<String> = [], marked: Set<String> = [], live: Set<String> = []
            for entry in listing.entries {
                for folder in FileTree.parents(of: entry.path) where !folders.insert(folder).inserted { break }
                if entry.kind == .folder { folders.insert(entry.path) }
                if entry.mark != .deleted {
                    if entry.kind == .folder { live.insert(entry.path) }
                    for folder in FileTree.parents(of: entry.path) where !live.insert(folder).inserted { break }
                }
                guard entry.mark != nil else { continue }
                for folder in FileTree.parents(of: entry.path) where !marked.insert(folder).inserted { break }
            }
            // a file replaced by a folder, or the reverse, is listed on both sides: what is on disk stays
            let clashes = Set(listing.entries.filter { $0.kind != .folder && $0.mark != .deleted && folders.contains($0.path) }.map(\.path))
            var children: [String: [FileTreeListing.Entry]] = [:], files: [FileTreeListing.Entry] = []
            func add(_ entry: FileTreeListing.Entry) { children[FileTree.parent(of: entry.path), default: []].append(entry) }
            for entry in listing.entries where entry.kind != .folder {
                if entry.mark == .deleted, folders.contains(entry.path) { continue }
                if !clashes.isEmpty, FileTree.parents(of: entry.path).contains(where: clashes.contains) { continue }
                add(entry)
                files.append(entry)
            }
            let ignored = Set(listing.entries.filter { $0.kind == .folder && $0.isIgnored }.map(\.path))
            for folder in folders where !clashes.contains(folder) {
                add(.init(path: folder, kind: .folder, mark: live.contains(folder) ? nil : .deleted, isIgnored: ignored.contains(folder)))
            }
            self.children = children.mapValues { entries in
                entries.map { (($0.kind == .file ? 1 : 0), $0.path.lowercased(), $0) }.sorted { ($0.0, $0.1, $0.2.path) < ($1.0, $1.1, $1.2.path) }.map(\.2)
            }
            self.marked = marked
            self.files = files
            isGit = listing.isGit
        }

        public func entry(_ path: String) -> FileTreeListing.Entry? { children[FileTree.parent(of: path)]?.first { $0.path == path } }
    }

    /// symbol is the SF Symbol a row is drawn with.
    public static func symbol(for row: Row) -> String {
        if row.kind == .folder { return row.isOpen ? "folder.fill" : "folder" }
        if row.kind == .repository { return "shippingbox" }
        let name = (row.path as NSString).lastPathComponent.lowercased()
        return symbols[(name as NSString).pathExtension] ?? symbols[name] ?? "doc"
    }

    private static let symbols: [String: String] = {
        let groups = [
            "swift": "swift",
            "terminal": "sh bash zsh fish",
            "chevron.left.forwardslash.chevron.right": "go c h cc cpp hpp m mm rs py rb js mjs ts tsx jsx java kt lua pl php sql zig html htm css scss xml vue",
            "curlybraces": "json jsonl ndjson yml yaml toml",
            "tablecells": "csv tsv",
            "doc.text": "md markdown txt rst log license",
            "doc.richtext": "pdf",
            "photo": "png jpg jpeg gif webp svg ico icns heic",
            "plus.forwardslash.minus": "diff patch",
            "gearshape": "conf cfg ini plist env mk makefile dockerfile lock entitlements xcconfig gitignore .gitignore .gitattributes .editorconfig .env",
            "archivebox": "zip tar gz tgz xz bz2 dmg"
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { symbol, names in names.split(separator: " ").map { (String($0), symbol) } })
    }()

    /// maxMatches bounds the rows a filter shows.
    static let maxMatches = 500

    private var nodes = Nodes(FileTreeListing(entries: [], isGit: true))
    public private(set) var open: Set<String> = []
    public private(set) var filter = ""
    /// base is the folder whose content is shown alone, empty for the whole tree.
    public private(set) var base = ""
    /// matches is the count of files the filter found, one past `maxMatches` when it stopped there; nil with no filter.
    public private(set) var matches: Int?
    /// matchesText says how many files the filter found, nil without one.
    public var matchesText: String? {
        guard let matches else { return nil }
        if matches == 0 { return "no matches" }
        return matches > Self.maxMatches ? "first \(Self.maxMatches) matches" : "\(matches) \(matches == 1 ? "match" : "matches")"
    }
    public private(set) var rows: [Row] = []
    public private(set) var selected: String?

    public init() {}

    public var selectedRow: Row? { rows.first { $0.path == selected } }

    public func entry(_ path: String) -> FileTreeListing.Entry? { nodes.entry(path) }

    /// lacks is true when `path` is gone, false when it is only in a folder that was not read.
    public func lacks(_ path: String) -> Bool {
        entry(path) == nil && (nodes.isGit || !filter.isEmpty || open.isSuperset(of: Self.parents(of: path)))
    }

    /// relative is the path under `root` of a `file` named by its absolute path, judged by the names alone; nil when it is outside.
    public static func relative(_ file: String, to root: String) -> String? {
        let base = LinkPolicy.lexicallyNormalizedAbsolutePath(root) + "/", file = LinkPolicy.lexicallyNormalizedAbsolutePath(file)
        return file.hasPrefix(base) ? String(file.dropFirst(base.count)) : nil
    }

    /// picture is the path under `root` a picture reference in `document` names, judged as in `relative`.
    static func picture(_ reference: String, in document: String, root: String) -> String? {
        guard !reference.hasPrefix("/"), !reference.hasPrefix("~"), !reference.utf8.contains(0) else { return nil }
        return relative(URL(fileURLWithPath: document).deletingLastPathComponent().path + "/" + reference, to: root)
    }

    /// restore is the place a page opens at, set before its first listing; `folder` is shown open whatever was remembered,
    /// and `narrowed` alone.
    public mutating func restore(_ place: FilePlaces.Place, folder: String? = nil, narrowed: String? = nil) {
        open = place.open
        for path in [place.selected, folder].compactMap({ $0 }) { open.formUnion(Self.parents(of: path)) }
        if let folder { open.insert(folder) }
        if let narrowed {
            base = narrowed
            open.formUnion([narrowed] + Self.parents(of: narrowed))
        }
        selected = place.selected ?? folder
    }

    /// narrow shows the content of `folder` alone, or the whole tree for an empty one.
    public mutating func narrow(to folder: String) {
        guard folder != base else { return }
        let left = base
        base = folder
        if folder.isEmpty { return reveal(selected ?? left) }
        // outside git only an open folder is read
        open.formUnion([folder] + Self.parents(of: folder))
        fill()
        if selectedRow == nil { selected = rows.first?.path }
    }

    /// take shows a newer listing. A selected row that is gone gives way to the one that takes its place.
    public mutating func take(_ nodes: Nodes) {
        let index = rows.firstIndex { $0.path == selected }
        self.nodes = nodes
        if !base.isEmpty, entry(base)?.kind != .folder { base = "" }
        fill()
        if !filter.isEmpty, selectedRow?.kind != .file { return selected = rows.first { $0.kind == .file }?.path ?? selected }
        guard selectedRow == nil else { return }
        selected = rows.isEmpty ? nil : rows[min(index ?? 0, rows.count - 1)].path
    }

    public mutating func setFilter(_ filter: String) {
        guard filter != self.filter else { return }
        self.filter = filter
        fill()
        if filter.isEmpty {
            // the row found by the filter stays in view once the whole tree is back
            if let selected { reveal(selected) }
        } else if selectedRow?.kind != .file {
            selected = rows.first { $0.kind == .file }?.path ?? selected
        }
    }

    public mutating func select(_ path: String) {
        if rows.contains(where: { $0.path == path }) { selected = path }
    }

    /// openParents opens the folders `path` is in.
    public mutating func openParents(of path: String) {
        open.formUnion(Self.parents(of: path))
        fill()
    }

    /// reveal selects `path`, opening the folders it is in.
    public mutating func reveal(_ path: String) {
        open.formUnion(Self.parents(of: path))
        if !base.isEmpty, !path.hasPrefix(base + "/") { base = "" }
        selected = path
        fill()
    }

    /// move steps the selection by `step` rows, over the found files alone while a filter is on.
    public mutating func move(by step: Int) {
        let steps = filter.isEmpty ? rows : rows.filter { $0.kind != .folder }
        guard !steps.isEmpty else { return }
        guard let at = steps.firstIndex(where: { $0.path == selected }) else { return selected = steps[0].path }
        selected = steps[min(max(0, at + step), steps.count - 1)].path
    }

    /// setOpen opens or closes `folder`; a filter shows every folder of its files open, so it does nothing then.
    public mutating func setOpen(_ folder: String, _ isOpen: Bool) {
        guard filter.isEmpty else { return }
        if isOpen { open.insert(folder) } else { open.remove(folder) }
        fill()
    }

    /// stepIn opens the selected folder, or moves to the first entry of an open one.
    public mutating func stepIn() {
        guard let row = selectedRow, row.kind == .folder, filter.isEmpty else { return }
        if !row.isOpen { return setOpen(row.path, true) }
        if nodes.children[row.path]?.isEmpty == false { move(by: 1) }
    }

    /// stepOut closes the selected folder, or moves to the folder the selection is in.
    public mutating func stepOut() {
        guard let row = selectedRow, filter.isEmpty else { return }
        if row.kind == .folder, row.isOpen { return setOpen(row.path, false) }
        let folder = Self.parent(of: row.path)
        guard !folder.isEmpty else { return }
        if folder == base { reveal(folder) } else { selected = folder }
    }

    private mutating func fill() {
        var rows: [Row] = [], kept: Set<String>?
        matches = nil
        if !filter.isEmpty {
            let needle = filter.lowercased()
            var found = 0, paths: Set<String> = []
            let inside = base.isEmpty ? "" : base + "/"
            for entry in nodes.files where entry.path.hasPrefix(inside) && entry.path.dropFirst(inside.count).lowercased().contains(needle) {
                found += 1
                guard found <= Self.maxMatches else { break }
                paths.insert(entry.path)
                paths.formUnion(Self.parents(of: entry.path))
            }
            matches = found
            kept = paths
        }
        func walk(_ folder: String, _ depth: Int) {
            for entry in nodes.children[folder] ?? [] {
                if let kept, !kept.contains(entry.path) { continue }
                let isOpen = entry.kind == .folder && (kept != nil || open.contains(entry.path))
                rows.append(Row(path: entry.path, depth: depth, kind: entry.kind, isOpen: isOpen, mark: entry.mark, holdsMark: nodes.marked.contains(entry.path),
                                isIgnored: entry.isIgnored))
                if isOpen { walk(entry.path, depth + 1) }
            }
        }
        walk(base, 0)
        self.rows = rows
    }

    /// shown is `name` as it may be drawn, its control and direction characters spelled out.
    public static func shown(_ name: String) -> String {
        guard name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return name }
        return name.unicodeScalars.map {
            // the joiner inside an emoji is a control character to Foundation
            CharacterSet.controlCharacters.contains($0) && $0.value != 0x200D ? "\\u{\(String($0.value, radix: 16))}" : String($0)
        }.joined()
    }

    static func parent(of path: String) -> String { path.lastIndex(of: "/").map { String(path[..<$0]) } ?? "" }

    /// precedes orders two paths as the tree lists them, a folder's content before the files beside it.
    public static func precedes(_ left: String, _ right: String) -> Bool {
        let left = left.split(separator: "/"), right = right.split(separator: "/")
        guard let at = zip(left, right).enumerated().first(where: { $1.0 != $1.1 })?.offset else { return left.count < right.count }
        let isFolder = (at + 1 < left.count, at + 1 < right.count)
        if isFolder.0 != isFolder.1 { return isFolder.0 }
        return (left[at].lowercased(), left[at]) < (right[at].lowercased(), right[at])
    }

    /// parents are the folders `path` is in, the closest first.
    public static func parents(of path: String) -> [String] {
        var found: [String] = [], folder = parent(of: path)
        while !folder.isEmpty {
            found.append(folder)
            folder = parent(of: folder)
        }
        return found
    }
}
