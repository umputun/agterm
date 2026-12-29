import Foundation

/// FolderRequest is what a Files page asks of the machine its folder is on: in this process, or over the page's channel.
/// `root` is the folder the page was opened with, or another worktree of its repository.
public enum FolderRequest: Codable, Sendable {
    /// open asks what a root is and where the page starts; nil is the folder shown last, the opened one at first.
    case open(root: String?)
    /// list names the version the page has, and the shown file, whose stamp comes back with the listing.
    case list(root: String, scope: FileTreeListing.Scope, known: Int?, shown: String?)
    case find(root: String, path: String)
    case file(root: String, path: String, showsDiff: Bool)
    /// copy asks a folder review for the version of `path` to show, keeps tells it what the page needs of those it has. Only
    /// a review page sends either.
    case copy(path: String, ReviewReading)
    case keeps(ReviewReading)
}

/// FolderAnswer answers a `FolderRequest`.
public enum FolderAnswer: Codable, Sendable {
    case opened(Opened)
    /// listed has no listing when the version the page has is still right.
    case listed(version: Int, listing: FileTreeListing?, stamp: BoundedFile.FileStamp?)
    /// found is nil for a path that is not in the folder.
    case found(FileTreeListing.Entry?)
    case file(File)
    case copied(Copied)
    /// kept says why the version with the open editor cannot get a note, nil when it can.
    case kept(refusal: String?)
    case failed(String)

    /// unread is why the folder could not be read, nil for any answer made from it. A review's copies listed alone count as
    /// unread once a page has `listed` the folder.
    public func unread(listed: Bool) -> String? {
        switch self {
        case .listed(version: 0, let found?, _): listed ? found.note ?? OverlayHtmlError.folderUnread : nil
        case .listed: nil
        case .failed(let message): message
        default: OverlayHtmlError.folderUnread
        }
    }

    public struct Copied: Codable, Sendable {
        public let file: ReviewFile
        /// isCopy is a version with a card or a note, which the review shows whatever the file holds now.
        public let isCopy: Bool
        /// refusal is why no note can go on this version.
        public let refusal: String?
        /// stamp is the file's own when `file` was read, nil for one read earlier.
        public let stamp: BoundedFile.FileStamp?
    }

    public struct Opened: Codable, Sendable {
        public let root: String
        public let isGit: Bool
        /// worktrees are the checkouts the page can move to, none for a folder inside one.
        public let worktrees: [FileTreeListing.Worktree]
        public var start = FolderStart()
        /// place names what is remembered of the folder, on the machine that has it.
        public var place: FolderPlace?

        enum CodingKeys: CodingKey { case root, isGit, worktrees, start }

        init(root: String, isGit: Bool, worktrees: [FileTreeListing.Worktree], place: FolderPlace) {
            self.root = root
            self.isGit = isGit
            self.worktrees = worktrees
            self.place = place
        }
    }

    public struct File: Codable, Sendable {
        /// path is nil when the folder may not show the file.
        public let path: String?
        public let stamp: BoundedFile.FileStamp?
        /// changes were made from `entry` and `base`, the newest the owner has; nil when they were not asked for.
        public let changes: FileChanges?
        public let entry: FileTreeListing.Entry?
        public let base: FileTreeListing.Base?
    }
}

/// FolderPlace is where `FilePlaces` keeps what the user left open under `root`.
public struct FolderPlace: Equatable, Sendable {
    let root: String
    let key: String
    let prefix: String
}

/// FolderState is what a Files page shows of its folder. The machine with the folder keeps it with the page, so the page
/// is the same after a lost connection or a move to another screen. Paths are relative to `root`.
public struct FolderState: Codable, Equatable, Sendable {
    /// maxOpenBytes bounds the open folders a report carries, maxListedBytes those a request for their content does,
    /// both as JSON. A request travels as base64 in its frame.
    static let maxOpenBytes = 32 * 1024
    static let maxListedBytes = 160 * 1024

    public var root: String
    public var open: Set<String> = []
    public var selected: String?
    public var kind: FileTreeListing.Kind?
    /// narrowed is the folder whose content is shown alone.
    public var narrowed: String?
    public var ignored = false
    /// diff is the Diff switch, showsChanges whether the shown file's lines are its changes: a file without any shows itself.
    public var diff = false
    public var shown: String?
    public var showsChanges = false
    public var base: String?
    public var error: String?

    public init(root: String) { self.root = root }

    /// bounded is this state as a report carries it.
    public var bounded: FolderState {
        var state = self
        state.open = open(within: Self.maxOpenBytes)
        return state
    }

    /// listed is the open folders a request for their content names.
    public var listed: Set<String> { open(within: Self.maxListedBytes) }

    // the folders the page cannot do without come first, the selected one among them since it is the one just opened
    private func open(within limit: Int) -> Set<String> {
        func size(_ folder: String) -> Int {
            folder.utf8.reduce(3) { $0 + ($1 < 0x20 ? 6 : $1 == UInt8(ascii: "/") || $1 == UInt8(ascii: "\"") || $1 == UInt8(ascii: "\\") ? 2 : 1) }
        }
        guard open.reduce(0, { $0 + size($1) }) > limit else { return open }
        let first = open.intersection([selected, shown, narrowed].compactMap { $0 }.flatMap { [$0] + FileTree.parents(of: $0) })
        var left = limit, kept: Set<String> = []
        for folder in first.sorted() + open.subtracting(first).sorted() {
            left -= size(folder)
            guard left >= 0 else { break }
            kept.insert(folder)
        }
        return kept
    }

    var node: ControlFileTreeNode {
        ControlFileTreeNode(root: root, path: selected, kind: kind?.rawValue, narrowed: narrowed, ignored: ignored ? true : nil,
                            diff: diff ? true : nil, base: base, error: error)
    }
}

/// FolderStart is how a Files page opens: at what it showed before it came to this screen, or where the user left the
/// repository, with `folder` shown open.
public struct FolderStart: Codable, Sendable {
    public var place = FilePlaces.Place()
    public var folder: String?
    /// state and its file's own `text` are nil for a page opened for the first time.
    public var state: FolderState?
    public var text: PresentationTextState?

    init() {}

    /// init is for the machine with the folder.
    @MainActor
    public init(_ page: HtmlOverlay, at place: FolderPlace, places: FilePlaces?) {
        guard let state = page.folderState, state.root == place.root else {
            self.place = places?.place(of: place.key).below(place.prefix) ?? .init()
            folder = page.openedFolder
            return
        }
        self.state = state
        text = AppStore.textState(page, markdown: true)
    }
}
