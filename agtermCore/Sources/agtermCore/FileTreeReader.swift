#if !os(iOS)
import Foundation

/// FileTreeReader reads one folder for a Files page: its list through git, or level by level outside git, and which
/// files under it may be opened. Every call blocks, so it runs off the main actor.
public struct FileTreeReader: Sendable {
    public struct Failure: Error, Equatable, Sendable {
        public let message: String
    }

    /// maxEntries bounds what is read from disk itself, a folder outside git and ignored ones, where nothing else limits it.
    static let maxEntries = 20_000

    let root: String
    private let run: HostIdentity.Run

    init(root: String, run: @escaping HostIdentity.Run = HostIdentity.runBounded) {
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
    struct Place: Equatable, Sendable {
        let isGit: Bool
        /// key names the repository, the same for all of its worktrees, or the folder itself outside git.
        let key: String
        /// prefix is the root's path from the top of its checkout, empty at the top and outside git, with a slash at its end.
        let prefix: String
        /// note says why a folder is read without git.
        let note: String?

        /// hasWorktrees is a root another worktree can take the place of.
        var hasWorktrees: Bool { isGit && prefix.isEmpty }
    }

    func place() -> Result<Place, Failure> {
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
    func list(_ place: Place, _ scope: FileTreeListing.Scope) -> Result<FileTreeListing, Failure> {
        guard place.isGit else { return plain(scope, note: place.note) }
        guard let listed = git(["ls-files", "-z", "--stage", "--cached", "--others", "--deleted", "--exclude-standard"]) else {
            return .failure(Failure(message: "git did not list the files in time"))
        }
        guard listed.status == 0 else { return .failure(Self.failure(listed)) }
        // an ignored folder opened by name has nothing git would list
        if listed.stdout.isEmpty, git(["check-ignore", "-q", "."])?.status == 0 { return plain(scope, note: nil) }
        let head = head(), found = head.flatMap { changed(since: $0.base) }
        var changes = found ?? [:], entries: [FileTreeListing.Entry] = [], seen: Set<String> = []
        let fields = Self.fields(listed.stdout).map(Self.listed), gone = Self.gone(fields)
        for field in fields where seen.insert(field.path).inserted {
            let change = changes.removeValue(forKey: field.path)
            // neither in the base nor on disk
            if change == nil, gone.contains(field.path) { continue }
            // a file removed from the index and still on disk is reported as deleted, and is on neither side of a rename
            let mark: FileTreeListing.Mark? = switch field.stage {
            case nil: found == nil ? nil : change == nil ? .untracked : .modified
            case "0": head?.base.commit == nil && head != nil ? .added : change?.mark
            default: .conflict
            }
            entries.append(.init(path: field.path, kind: field.isRepository ? .repository : .file, mark: mark, from: mark == .renamed ? change?.from : nil))
        }
        for (path, change) in changes {
            // one git no longer tracks can still be there, ignored
            let mark = change.mark == .deleted && isFile(path) ? .modified : change.mark
            entries.append(.init(path: path, mark: mark, from: change.from))
            seen.insert(path)
        }
        var notes = found == nil ? ["git could not compare, changes are not marked"] : []
        if scope.ignored {
            if let (ignored, cut) = ignored(scope.open) {
                entries += ignored.filter { $0.kind == .folder || !seen.contains($0.path) }
                if cut { notes.append("only the first \(Self.maxEntries) ignored entries are shown") }
            } else {
                notes.append("ignored files could not be listed")
            }
        }
        return .success(FileTreeListing(entries: entries, branch: head?.branch, base: found == nil ? nil : head?.base, isGit: true, note: notes.isEmpty ? nil : notes.joined(separator: ", ")))
    }

    // a link is one too, whatever it leads to
    private func isFile(_ path: String) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: root + "/" + path))?[.type] as? FileAttributeType
        return type == .typeRegular || type == .typeSymbolicLink
    }

    /// files are those of `paths` the tree of this folder shows as files, or why it cannot be read.
    func files(_ paths: Set<String>) -> Result<Set<String>, Failure> {
        let scope = FileTreeListing.Scope(open: Set(paths.flatMap(FileTree.parents)), ignored: true)
        return place().flatMap { list($0, scope) }.map { listing in
            let nodes = FileTree.Nodes(listing)
            return paths.filter { nodes.entry($0)?.kind == .file }
        }
    }

    // the remote's main branch is asked for each time, since a fetch can add, move or remove it
    private func head() -> (branch: String?, base: FileTreeListing.Base)? {
        func branch(_ name: String) -> String? { name.hasPrefix("refs/heads/") ? String(name.dropFirst(11)) : nil }
        let main = "refs/remotes/origin/HEAD"
        guard let both = git(["rev-parse", "HEAD...\(main)", "--symbolic-full-name", "HEAD", main]) else { return nil }
        let lines = Self.text(both.stdout).split(separator: "\n").map(String.init)
        if both.status == 0, lines.count > 3 {
            let fork = lines.first { $0.hasPrefix("^") }.map { String($0.dropFirst()) }
            let name = lines[lines.count - 1].replacingOccurrences(of: "refs/remotes/origin/", with: "")
            return (branch(lines[lines.count - 2]), .init(commit: fork ?? lines[0], main: fork == nil ? nil : name))
        }
        guard let own = git(["rev-parse", "HEAD", "--symbolic-full-name", "HEAD"]) else { return nil }
        let last = Self.text(own.stdout).split(separator: "\n").map(String.init)
        if own.status == 0, last.count == 2 { return (branch(last[1]), .init(commit: last[0], main: nil)) }
        guard let unborn = git(["symbolic-ref", "HEAD"]), unborn.status == 0 else { return nil }
        return (branch(Self.text(unborn.stdout).trimmingCharacters(in: .newlines)), .init(commit: nil, main: nil))
    }

    // limited to the folder, so a file renamed into it from outside is an added one
    private func changed(since base: FileTreeListing.Base) -> [String: (mark: FileTreeListing.Mark, from: String?)]? {
        guard let commit = base.commit else { return [:] }
        guard let listed = git(["diff", "--name-status", "-z", "-M", "--no-ext-diff", "--no-textconv", "--relative", commit, "--", "."]),
              listed.status == 0 else { return nil }
        return Self.changed(listed.stdout)
    }

    // git names a wholly ignored folder once; what is in one is read from disk as it is opened
    private func ignored(_ open: Set<String>) -> (entries: [FileTreeListing.Entry], cut: Bool)? {
        guard let listed = git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"]), listed.status == 0 else { return nil }
        var entries: [FileTreeListing.Entry] = [], isCut = false
        for field in Self.fields(listed.stdout) where field != "./" {
            let isFolder = field.hasSuffix("/"), path = isFolder ? String(field.dropLast()) : field
            entries.append(.init(path: path, kind: isFolder ? .folder : .file, isIgnored: true))
            guard isFolder, open.contains(path) else { continue }
            guard let (found, cut) = walk(from: path, room: max(0, Self.maxEntries - entries.count), into: { open.contains($0) }) else { continue }
            entries += found.map { .init(path: $0.path, kind: $0.kind, isIgnored: true) }
            isCut = isCut || cut
        }
        return (entries, isCut)
    }

    /// worktrees are the repository's checkouts that exist, the main one first; the one shown has the root as its path.
    func worktrees() -> [FileTreeListing.Worktree] {
        guard Self.hasGit, let listed = git(["worktree", "list", "--porcelain"]), listed.status == 0 else { return [] }
        let own = Self.resolved(root)
        return Self.worktrees(Self.text(listed.stdout)).map {
            Self.resolved($0.path) == own ? .init(path: root, branch: $0.branch, isMain: $0.isMain) : $0
        }
    }

    static func worktrees(_ text: String) -> [FileTreeListing.Worktree] {
        text.components(separatedBy: "\n\n").enumerated().compactMap { index, record in
            var fields: [Substring: Substring] = [:]
            for line in record.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1)
                fields[parts[0]] = parts.count > 1 ? parts[1] : ""
            }
            guard let path = fields["worktree"], fields["bare"] == nil, fields["prunable"] == nil else { return nil }
            let branch = fields["branch"].map { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : String($0) }
            return .init(path: String(path), branch: branch, isMain: index == 0)
        }
    }

    /// Start is where a page asked for from a pane opens: a root, and the folder in it to show open.
    public struct Start: Equatable, Sendable {
        public let root: String
        public let folder: String?
    }

    /// parentsFirst orders the processes of one job, each given with its parent, for `start`.
    public static func parentsFirst(_ members: [(pid: Int32, parent: Int32)]) -> [Int32] {
        let parents = Dictionary(members.map { ($0.pid, $0.parent) }) { first, _ in first }
        func depth(_ pid: Int32) -> Int {
            var depth = 0, at = pid
            while let parent = parents[at], parents[parent] != nil, depth < members.count { (at, depth) = (parent, depth + 1) }
            return depth
        }
        return members.map { (depth($0.pid), $0.pid) }.sorted { $0 < $1 }.map(\.1)
    }

    /// start is the checkout `directory`, a shell's, is in, or `directory` itself outside git. A program working in another
    /// linked worktree of the repository wins, since an agent that moved to one leaves its shell behind. `programs` are the
    /// running ones' directories, parents before their children.
    public static func start(from directory: String, programs: [String]) -> Result<Start, Failure> {
        found(from: directory, programs: programs).flatMap { start in
            refusal(for: start.root).map { .failure(Failure(message: $0)) } ?? .success(start)
        }
    }

    private static func found(from directory: String, programs: [String]) -> Result<Start, Failure> {
        let here = FileTreeReader(root: directory)
        switch here.place() {
        case .failure(let failure): return .failure(failure)
        case .success(let place) where !place.isGit: return .success(Start(root: directory, folder: nil))
        case .success: break
        }
        let known = here.worktrees().map { ($0, resolved($0.path)) }, own = resolved(directory)
        func checkout(of folder: String) -> (FileTreeListing.Worktree, String)? {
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
    func locate(_ path: String) -> String? { Self.locate(path, in: root) }

    /// picture is the file a picture reference in `document` names, under the rule of `locate`.
    static func picture(_ reference: String, in document: String, root: String) -> String? {
        FileTree.picture(reference, in: document, root: root).flatMap { locate($0, in: root) }.map(resolved)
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

    static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: - git

    // asked for each page, since a server outlives an install of git
    #if os(macOS)
    // without the developer tools `/usr/bin/git` opens an install dialog
    private static var hasGit: Bool { HostIdentity.runBounded(["/usr/bin/xcode-select", "-p"])?.status == 0 }
    private static let program: String? = "/usr/bin/git"
    #else
    private static var hasGit: Bool { program != nil }
    private static var program: String? { HostIdentity.executable("git") }
    #endif

    func git(_ arguments: [String]) -> HostIdentity.Output? {
        guard let program = Self.program else { return nil }
        let inherited = ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY", "GIT_COMMON_DIR", "GIT_NAMESPACE"]
        return run(["/usr/bin/env"] + inherited.flatMap { ["-u", $0] } + ["LC_ALL=C", program, "-C", root, "--no-optional-locks", "-c", "core.fsmonitor=false"]
            + arguments)
    }

    static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private static func fields(_ data: Data) -> [String] { data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) } }

    private static func failure(_ output: HostIdentity.Output) -> Failure {
        let line = text(output.stderr).split(separator: "\n").first.map(String.init) ?? "git failed"
        return Failure(message: line.replacingOccurrences(of: "fatal: ", with: "git: "))
    }

    private typealias Listed = (path: String, stage: Substring?, isRepository: Bool)

    // a tracked file comes as `mode hash stage<tab>path`, a submodule with the mode 160000, and an unmerged file once for
    // each stage above 0; an untracked one is its path alone, with a slash at the end when it is a repository of its own
    private static func listed(_ field: String) -> Listed {
        if let tab = field.utf8.firstIndex(of: 0x09) {
            let head = field[..<tab].split(separator: " ")
            if head.count == 3, head[0].count == 6, head[1].count >= 40 { return (String(field[field.index(after: tab)...]), head[2], head[0] == "160000") }
        }
        return field.hasSuffix("/") ? (String(field.dropLast()), nil, true) : (field, nil, false)
    }

    // a tracked file missing on disk is named a second time
    private static func gone(_ fields: [Listed]) -> Set<String> {
        var seen: Set<String> = []
        return Set(fields.filter { $0.stage == "0" && !seen.insert($0.path).inserted }.map(\.path))
    }

    private static func changed(_ data: Data) -> [String: (mark: FileTreeListing.Mark, from: String?)] {
        var changes: [String: (mark: FileTreeListing.Mark, from: String?)] = [:], fields = fields(data)[...]
        while let code = fields.popFirst(), let path = fields.popFirst() {
            switch code.first {
            case "R", "C":
                guard let new = fields.popFirst() else { return changes }
                changes[new] = code.hasPrefix("R") ? (.renamed, path) : (.added, nil)
            case "A": changes[path] = (.added, nil)
            case "D": changes[path] = (.deleted, nil)
            case "U": changes[path] = (.conflict, nil)
            // an unmerged file is reported a second time for its content
            default: if changes[path] == nil { changes[path] = (.modified, nil) }
            }
        }
        return changes
    }

    // MARK: - plain folders

    private func plain(_ scope: FileTreeListing.Scope, note: String?) -> Result<FileTreeListing, Failure> {
        guard let (entries, cut) = walk(from: "", room: Self.maxEntries, into: { scope.whole || scope.open.contains($0) }) else {
            return .failure(Failure(message: OverlayHtmlError.folderUnread))
        }
        let notes = [note, cut ? "only the first \(Self.maxEntries) entries are shown" : nil].compactMap { $0 }
        return .success(FileTreeListing(entries: entries, isGit: false, note: notes.isEmpty ? nil : notes.joined(separator: ", ")))
    }

    // nil when `top` itself cannot be read
    private func walk(from top: String, room: Int, into reads: (String) -> Bool) -> (entries: [FileTreeListing.Entry], cut: Bool)? {
        var entries: [FileTreeListing.Entry] = [], queue = [top]
        while !queue.isEmpty {
            let folder = queue.removeFirst(), path = folder.isEmpty ? root : root + "/" + folder
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
                if folder == top { return nil }
                continue
            }
            for name in names.sorted() where name.lowercased() != ".git" {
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
