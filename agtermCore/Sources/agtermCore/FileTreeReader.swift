#if !os(iOS)
import Foundation

/// FileTreeReader reads one folder for a Files page: its list through git, or level by level outside git, and which
/// files under it may be opened. Every call blocks, so it runs off the main actor.
public struct FileTreeReader: Sendable {
    public struct Failure: Error, Equatable, Sendable {
        public let message: String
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

    /// list reads the folder. Outside git only the `open` folders are read, or with `whole` everything below the root.
    public func list(open: Set<String>, whole: Bool) -> Result<FileTreeListing, Failure> {
        guard Self.hasGit else { return .success(plain(open: open, whole: whole, note: "git is not installed")) }
        guard let place = git(["rev-parse", "--show-prefix"]) else { return .failure(Failure(message: "git did not answer in time")) }
        if place.status != 0 {
            // any other refusal is shown: read as a plain folder, a repository would show the files it ignores
            guard Self.text(place.stderr).contains("not a git repository") else { return .failure(Self.failure(place)) }
            return .success(plain(open: open, whole: whole, note: nil))
        }
        guard let listed = git(["ls-files", "-z", "--stage", "--cached", "--others", "--exclude-standard"]) else {
            return .failure(Failure(message: "git did not list the files in time"))
        }
        guard listed.status == 0 else { return .failure(Self.failure(listed)) }
        // an ignored folder opened by name has nothing git would list
        if listed.stdout.isEmpty, git(["check-ignore", "-q", "."])?.status == 0 {
            return .success(plain(open: open, whole: whole, note: nil))
        }
        let status = git(["status", "--porcelain=v1", "-z", "--branch", "--no-ahead-behind", "--untracked-files=all", "--", "."])
        let read = status.flatMap { $0.status == 0 ? Self.status($0.stdout, prefix: Self.text(place.stdout).trimmingCharacters(in: .newlines)) : nil }
        var marks = read?.marks ?? [:], entries: [FileTreeListing.Entry] = [], seen: Set<String> = []
        for (path, isRepository) in Self.fields(listed.stdout).map(Self.listed) where seen.insert(path).inserted {
            entries.append(.init(path: path, kind: isRepository ? .repository : .file, mark: marks.removeValue(forKey: path)))
        }
        // a file whose removal is staged is in the status alone
        entries += marks.filter { !seen.contains($0.key) }.map { .init(path: $0.key, mark: $0.value) }
        return .success(FileTreeListing(entries: entries, branch: read?.branch, isGit: true, note: read == nil ? "git status failed, changes are not marked" : nil))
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
        let base = LinkPolicy.lexicallyNormalizedAbsolutePath(root), file = LinkPolicy.lexicallyNormalizedAbsolutePath(folder + "/" + reference)
        guard file.hasPrefix(base + "/") else { return nil }
        return locate(String(file.dropFirst(base.count + 1)), in: root).map(resolved)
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

    private func plain(open: Set<String>, whole: Bool, note: String?) -> FileTreeListing {
        var entries: [FileTreeListing.Entry] = [], queue = [""], cut = false
        while !queue.isEmpty, !cut {
            let folder = queue.removeFirst(), path = folder.isEmpty ? root : root + "/" + folder
            for name in (try? FileManager.default.contentsOfDirectory(atPath: path))?.sorted() ?? [] where name.lowercased() != ".git" {
                guard entries.count < Self.maxEntries else {
                    cut = true
                    break
                }
                let entry = folder.isEmpty ? name : folder + "/" + name
                // a link is one entry and never followed, so a loop of links ends here
                let type = (try? FileManager.default.attributesOfItem(atPath: root + "/" + entry))?[.type] as? FileAttributeType
                entries.append(.init(path: entry, kind: type == .typeDirectory ? .folder : .file))
                if type == .typeDirectory, whole || open.contains(entry) { queue.append(entry) }
            }
        }
        let notes = [note, cut ? "only the first \(Self.maxEntries) entries are shown" : nil].compactMap { $0 }
        return FileTreeListing(entries: entries, isGit: false, note: notes.isEmpty ? nil : notes.joined(separator: ", "))
    }
}
#endif
