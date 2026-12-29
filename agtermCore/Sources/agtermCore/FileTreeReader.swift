#if !os(iOS)
import Foundation

/// FileTreeReader reads one folder for a Files page: its list through git, or level by level outside git, and which
/// files under it may be opened. Every call blocks, so it runs off the main actor.
public struct FileTreeReader: Sendable {
    public struct Failure: Error, Equatable, Sendable {
        public let message: String

        public init(message: String) { self.message = message }
    }

    /// maxEntries bounds what is read outside git, where nothing else limits a folder.
    static let maxEntries = 20_000

    public let root: String
    private let run: HostIdentity.Run

    public init(root: String, run: @escaping HostIdentity.Run = HostIdentity.runBounded) {
        self.root = root
        self.run = run
    }

    /// refusal says why `folder` cannot be opened, nil when it can.
    public static func refusal(for folder: String, home: String = NSHomeDirectory()) -> String? {
        let real = resolved(folder)
        if real == "/" || real == resolved(home) { return OverlayHtmlError.folderTooBroad }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: real, isDirectory: &isFolder), isFolder.boolValue else { return OverlayHtmlError.folderMissing(folder) }
        return FileManager.default.isReadableFile(atPath: real) ? nil : OverlayHtmlError.folderUnreadable(folder)
    }

    /// Place is what a root is, looked up once per open: everything read later is a listing.
    public struct Place: Equatable, Sendable {
        public let isGit: Bool
        /// key names the repository, the same for all of its worktrees, or the folder itself outside git.
        public let key: String
        /// prefix is the root's path from the top of its checkout, empty at the top and outside git, with a slash at its end.
        public let prefix: String
        /// note says why a folder is read without git.
        let note: String?

        /// hasWorktrees is a root another worktree can take the place of.
        public var hasWorktrees: Bool { isGit && prefix.isEmpty }
    }

    /// Scope is what a listing takes in.
    public struct Scope: Equatable, Sendable {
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

    public func place() -> Result<Place, Failure> {
        func plain(_ note: String?) -> Place { Place(isGit: false, key: Self.resolved(root), prefix: "", note: note) }
        guard Self.hasGit else { return .success(plain("git is not installed")) }
        guard let found = git(["rev-parse", "--is-inside-work-tree", "--git-common-dir", "--show-prefix"]) else {
            return .failure(Failure(message: "git did not answer in time"))
        }
        if found.status != 0 {
            // any other refusal is shown: read as a plain folder, a repository would show the files it ignores
            return Self.text(found.stderr).contains("not a git repository") ? .success(plain(nil)) : .failure(Self.failure(found))
        }
        let lines = Self.text(found.stdout).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count > 2, lines[0] == "true" else { return .failure(Failure(message: "\(root) is git's own folder, not a checkout")) }
        // git 2.30 cannot be asked for an absolute one
        let common = lines[1].hasPrefix("/") ? lines[1] : root + "/" + lines[1]
        return .success(Place(isGit: true, key: Self.resolved(common), prefix: lines[2], note: nil))
    }

    /// list reads the folder `place` was found for.
    public func list(_ place: Place, _ scope: Scope) -> Result<FileTreeListing, Failure> {
        guard place.isGit else { return .success(plain(scope, note: place.note)) }
        guard let listed = git(["ls-files", "-z", "--stage", "--cached", "--others", "--exclude-standard"]) else {
            return .failure(Failure(message: "git did not list the files in time"))
        }
        guard listed.status == 0 else { return .failure(Self.failure(listed)) }
        // an ignored folder opened by name has nothing git would list
        if listed.stdout.isEmpty, git(["check-ignore", "-q", "."])?.status == 0 { return .success(plain(scope, note: nil)) }
        let status = git(["status", "--porcelain=v1", "-z", "--branch", "--no-ahead-behind", "--untracked-files=all", "--", "."])
        let read = status.flatMap { $0.status == 0 ? Self.status($0.stdout, prefix: place.prefix) : nil }
        var marks = read?.marks ?? [:], entries: [FileTreeListing.Entry] = [], seen: Set<String> = []
        for (path, isRepository) in Self.fields(listed.stdout).map(Self.listed) where seen.insert(path).inserted {
            entries.append(.init(path: path, kind: isRepository ? .repository : .file, mark: marks.removeValue(forKey: path)))
        }
        // a file whose removal is staged is in the status alone
        entries += marks.filter { !seen.contains($0.key) }.map { .init(path: $0.key, mark: $0.value) }
        var notes = read == nil ? ["git status failed, changes are not marked"] : []
        if scope.ignored {
            if let (ignored, cut) = ignored(scope.open) {
                entries += ignored.filter { !seen.contains($0.path) }
                if cut { notes.append("only the first \(Self.maxEntries) ignored entries are shown") }
            } else {
                notes.append("ignored files could not be listed")
            }
        }
        return .success(FileTreeListing(entries: entries, branch: read?.branch, isGit: true, note: notes.isEmpty ? nil : notes.joined(separator: ", ")))
    }

    // git names a wholly ignored folder once; what is in one is read from disk as it is opened
    private func ignored(_ open: Set<String>) -> (entries: [FileTreeListing.Entry], cut: Bool)? {
        guard let listed = git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"]), listed.status == 0 else { return nil }
        var entries: [FileTreeListing.Entry] = [], isCut = false
        for field in Self.fields(listed.stdout) where field != "./" {
            let isFolder = field.hasSuffix("/"), path = isFolder ? String(field.dropLast()) : field
            entries.append(.init(path: path, kind: isFolder ? .folder : .file, isIgnored: true))
            guard isFolder, open.contains(path) else { continue }
            let (found, cut) = walk(from: path, room: max(0, Self.maxEntries - entries.count)) { open.contains($0) }
            entries += found.map { .init(path: $0.path, kind: $0.kind, isIgnored: true) }
            isCut = isCut || cut
        }
        return (entries, isCut)
    }

    /// Worktree is one checkout of the root's repository.
    public struct Worktree: Equatable, Sendable {
        public let path: String
        /// branch is nil for a detached head.
        public let branch: String?
        public let isMain: Bool
    }

    /// worktrees are the repository's checkouts that exist, the main one first; the one shown has the root as its path.
    public func worktrees() -> [Worktree] {
        guard Self.hasGit, let listed = git(["worktree", "list", "--porcelain"]), listed.status == 0 else { return [] }
        let own = Self.resolved(root)
        return Self.worktrees(Self.text(listed.stdout)).map {
            Self.resolved($0.path) == own ? Worktree(path: root, branch: $0.branch, isMain: $0.isMain) : $0
        }
    }

    static func worktrees(_ text: String) -> [Worktree] {
        text.components(separatedBy: "\n\n").enumerated().compactMap { index, record in
            var fields: [Substring: Substring] = [:]
            for line in record.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1)
                fields[parts[0]] = parts.count > 1 ? parts[1] : ""
            }
            guard let path = fields["worktree"], fields["bare"] == nil, fields["prunable"] == nil else { return nil }
            let branch = fields["branch"].map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : String($0) }
            return Worktree(path: String(path), branch: branch, isMain: index == 0)
        }
    }

    /// Start is where a page asked for from a pane opens: a root, and the folder in it to show open.
    public struct Start: Equatable, Sendable {
        public let root: String
        public let folder: String?
    }

    /// start is the checkout `directory`, a shell's, is in, or `directory` itself outside git. A program working in another
    /// linked worktree of the repository wins, since an agent that moved to one leaves its shell behind. `programs` are the
    /// running ones' directories, parents before their children.
    public static func start(from directory: String, programs: [String]) -> Result<Start, Failure> {
        let here = FileTreeReader(root: directory)
        switch here.place() {
        case .failure(let failure): return .failure(failure)
        case .success(let place) where !place.isGit: return .success(Start(root: directory, folder: nil))
        case .success: break
        }
        let known = here.worktrees().map { ($0, resolved($0.path)) }, own = resolved(directory)
        func checkout(of folder: String) -> (Worktree, String)? {
            known.filter { folder == $0.1 || folder.hasPrefix($0.1 + "/") }.max { $0.1.utf8.count < $1.1.utf8.count }
        }
        // a repository of its own inside a checkout, a submodule included, is not in the list
        func belongs(_ folder: String, to root: String) -> Bool {
            var at = folder
            while at != root, at.count > root.count {
                if FileManager.default.fileExists(atPath: at + "/.git") { return false }
                at = (at as NSString).deletingLastPathComponent
            }
            return true
        }
        func start(_ root: String, _ folder: String) -> Start {
            Start(root: root, folder: folder == root ? nil : String(folder.dropFirst(root.count + 1)))
        }
        let shell = checkout(of: own)
        for program in programs {
            let folder = resolved(program)
            if let found = checkout(of: folder), !found.0.isMain, found.1 != shell?.1, belongs(folder, to: found.1) { return .success(start(found.1, folder)) }
        }
        guard let shell else { return .failure(Failure(message: "git did not list the checkout of \(directory)")) }
        return .success(start(shell.1, own))
    }

    /// locate is the file a path of the listing names, nil when it is not one this folder may show: outside the root
    /// once links are followed, or git's own.
    public func locate(_ path: String) -> String? { Self.locate(path, in: root) }

    /// source is how the file at `path` is shown, by its extension: anything but a picture, a PDF or markdown is read as text.
    public static func source(for path: String) -> HtmlSource {
        let type = URL(fileURLWithPath: path).pathExtension.lowercased()
        if LinkPolicy.imageExtensions.contains(type) { return .image(path: path) }
        if LinkPolicy.markdownExtensions.contains(type) { return .markdown(path: path) }
        return PdfPage.extensions.contains(type) ? .pdf(path: path) : .text(path: path, line: nil)
    }

    /// picture is the file a picture reference in `document` names, under the rule of `locate`.
    public static func picture(_ reference: String, in document: String, root: String) -> String? {
        let folder = URL(fileURLWithPath: document).deletingLastPathComponent().path
        guard !reference.hasPrefix("/"), !reference.hasPrefix("~"), !reference.utf8.contains(0) else { return nil }
        return relative(folder + "/" + reference, to: root).flatMap { locate($0, in: root) }.map(resolved)
    }

    /// relative is the path in the folder of a `file` named by its absolute path, nil when it is outside.
    public func relative(_ file: String) -> String? { Self.relative(file, to: root) }

    private static func relative(_ file: String, to root: String) -> String? {
        let base = LinkPolicy.lexicallyNormalizedAbsolutePath(root) + "/", file = LinkPolicy.lexicallyNormalizedAbsolutePath(file)
        return file.hasPrefix(base) ? String(file.dropFirst(base.count)) : nil
    }

    private static func locate(_ path: String, in root: String) -> String? {
        guard allowed(path) else { return nil }
        let file = root + "/" + path, base = resolved(root), real = resolved(file)
        guard real.hasPrefix(base + "/"), allowed(String(real.dropFirst(base.count + 1))) else { return nil }
        return file
    }

    private static func allowed(_ path: String) -> Bool {
        !path.utf8.contains(0) && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !["", ".", ".."].contains($0) && $0.lowercased() != ".git"
        }
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: - git

    #if os(macOS)
    // without the developer tools `/usr/bin/git` opens an install dialog
    private static let hasGit = HostIdentity.runBounded(["/usr/bin/xcode-select", "-p"])?.status == 0
    #else
    private static let hasGit = HostIdentity.runBounded(["git", "--version"])?.status == 0
    #endif

    private func git(_ arguments: [String]) -> HostIdentity.Output? {
        let inherited = ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR", "GIT_NAMESPACE"]
        return run(["/usr/bin/env"] + inherited.flatMap { ["-u", $0] } + ["LC_ALL=C", "/usr/bin/git", "-C", root, "--no-optional-locks", "-c", "core.fsmonitor=false"]
            + arguments)
    }

    private static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private static func fields(_ data: Data) -> [String] { data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } }

    private static func failure(_ output: HostIdentity.Output) -> Failure {
        let line = text(output.stderr).split(separator: "\n").first.map(String.init) ?? "git failed"
        return Failure(message: line.replacingOccurrences(of: "fatal: ", with: "git: "))
    }

    // a tracked file comes as `mode hash stage<tab>path`, a submodule with the mode 160000; an untracked one is its path
    // alone, with a slash at the end when it is a repository of its own
    static func listed(_ field: String) -> (path: String, isRepository: Bool) {
        if let tab = field.utf8.firstIndex(of: 0x09) {
            let head = field[..<tab].split(separator: " ")
            if head.count == 3, head[0].count == 6, head[1].count >= 40 { return (String(field[field.index(after: tab)...]), head[0] == "160000") }
        }
        return field.hasSuffix("/") ? (String(field.dropLast()), true) : (field, false)
    }

    // paths come from the top of the repository, whatever folder was asked about
    static func status(_ data: Data, prefix: String) -> (branch: String?, marks: [String: FileTreeListing.Mark]) {
        var branch: String?, marks: [String: FileTreeListing.Mark] = [:], fields = fields(data)[...]
        while let field = fields.popFirst() {
            guard field.count > 3 else { continue }
            let code = String(field.prefix(2)), path = String(field.dropFirst(3))
            if code == "##" {
                branch = branchName(path)
                continue
            }
            // the old name of a renamed file follows in a field of its own
            if code.contains("R") || code.contains("C") { fields = fields.dropFirst() }
            if path.hasPrefix(prefix), let mark = mark(code) { marks[listed(String(path.dropFirst(prefix.count))).path] = mark }
        }
        return (branch, marks)
    }

    private static func branchName(_ header: String) -> String? {
        if header.hasPrefix("HEAD (no branch)") { return nil }
        let name = header.hasPrefix("No commits yet on ") ? String(header.dropFirst("No commits yet on ".count)) : header
        return name.range(of: "...").map { String(name[..<$0.lowerBound]) } ?? name
    }

    private static func mark(_ code: String) -> FileTreeListing.Mark? {
        switch code {
        case "??": .untracked
        case "!!": nil
        case "AA", "DD": .conflict
        case _ where code.contains("U"): .conflict
        case _ where code.hasSuffix("D"), "D ": .deleted
        case _ where code.contains("R"): .renamed
        case _ where code.contains("A") || code.contains("C"): .added
        default: .modified
        }
    }

    // MARK: - plain folders

    private func plain(_ scope: Scope, note: String?) -> FileTreeListing {
        let (entries, cut) = walk(from: "", room: Self.maxEntries) { scope.whole || scope.open.contains($0) }
        let notes = [note, cut ? "only the first \(Self.maxEntries) entries are shown" : nil].compactMap { $0 }
        return FileTreeListing(entries: entries, isGit: false, note: notes.isEmpty ? nil : notes.joined(separator: ", "))
    }

    private func walk(from top: String, room: Int, into reads: (String) -> Bool) -> (entries: [FileTreeListing.Entry], cut: Bool) {
        var entries: [FileTreeListing.Entry] = [], queue = [top]
        while !queue.isEmpty {
            let folder = queue.removeFirst(), path = folder.isEmpty ? root : root + "/" + folder
            for name in (try? FileManager.default.contentsOfDirectory(atPath: path))?.sorted() ?? [] where name.lowercased() != ".git" {
                guard entries.count < room else { return (entries, true) }
                let entry = folder.isEmpty ? name : folder + "/" + name
                // a link is one entry and never followed, so a loop of links ends here
                let type = (try? FileManager.default.attributesOfItem(atPath: root + "/" + entry))?[.type] as? FileAttributeType
                entries.append(.init(path: entry, kind: type == .typeDirectory ? .folder : .file))
                if type == .typeDirectory, reads(entry) { queue.append(entry) }
            }
        }
        return (entries, false)
    }
}
#endif
