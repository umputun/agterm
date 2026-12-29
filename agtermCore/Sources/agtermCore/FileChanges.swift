import Foundation

/// FileChanges is what one file of a Files page changed since the `FileTreeListing.Base`.
public struct FileChanges: Codable, Sendable {
    /// diff is the whole file with its old and new lines, nil when no line changed or it could not be read.
    public let diff: ReviewDiff?
    /// note says what the lines do not: that the file is new, renamed, binary or unchanged, or why there is no diff.
    public let note: String?
    /// isDeletion holds for a file with no lines to show too.
    let isDeletion: Bool
    // the page that draws the lines may be on another machine, and reads them from git's own text
    private let patch: Data?

    private enum CodingKeys: CodingKey { case patch, note }

    init(diff: ReviewDiff? = nil, note: String?, isDeletion: Bool = false, patch: Data? = nil) {
        self.diff = diff
        self.note = note
        self.isDeletion = isDeletion
        self.patch = patch
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let patch = try container.decodeIfPresent(Data.self, forKey: .patch) {
            self.init(patch)
        } else {
            self.init(note: try container.decodeIfPresent(String.self, forKey: .note))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(patch, forKey: .patch)
        if patch == nil { try container.encodeIfPresent(note, forKey: .note) }
    }

    init(_ patch: Data) {
        let diff = ReviewDiff(ReviewPatch(ReviewPatch.cleaned(patch)))
        let kinds: [String?] = diff.files.map {
            switch $0.status {
            case .added: "new file"
            case .deleted: "deleted"
            case .modified, .renamed: nil
            }
        }
        // git prints a file that became a link, or the reverse, as one removed and one added
        let notes = (diff.files.count > 1 ? ["changed its type"] : kinds.compactMap { $0 }) + diff.files.flatMap(\.facts)
        self.init(diff: diff.layout.rows.isEmpty ? nil : diff, note: notes.isEmpty ? diff.files.isEmpty ? "no changes" : nil : notes.joined(separator: ", "),
                  isDeletion: diff.files.map(\.status) == [.deleted], patch: patch)
    }
}

#if !os(iOS)

extension FileTreeReader {
    /// changes reads what `entry` changed since `base`, which is nil when git could not compare the folder.
    public func changes(of entry: FileTreeListing.Entry, since base: FileTreeListing.Base?) -> FileChanges {
        if entry.isIgnored { return FileChanges(note: "ignored by git") }
        let failed = FileChanges(note: "git could not compare it"), tooLarge = FileChanges(note: "too large to compare")
        guard let base else { return failed }
        guard let mark = entry.mark else { return FileChanges(note: "no changes") }
        let size = (try? FileManager.default.attributesOfItem(atPath: root + "/" + entry.path))?[.size] as? Int
        if mark != .deleted, size ?? 0 > TextPage.maxBytes { return tooLarge }
        guard let commit = base.commit, mark != .untracked else {
            // git reports a difference, always there against nothing, with 1
            return patch(["--no-index", "--", "/dev/null", entry.path], answers: 1) ?? failed
        }
        if mark != .added {
            let old = git(["cat-file", "-s", "\(commit):./\(entry.from ?? entry.path)"]).flatMap { Int(Self.text($0.stdout).trimmingCharacters(in: .newlines)) }
            if old ?? 0 > TextPage.maxBytes { return tooLarge }
        }
        guard let found = patch(["--relative", "-M", commit, "--"] + [entry.from, entry.path].compactMap { $0 }) else { return failed }
        // a file git no longer tracks is compared by its content, since git calls it deleted while it is on disk
        guard mark == .modified, found.isDeletion else { return found }
        return patch(["\(commit):./\(entry.path)", "--", entry.path]) ?? failed
    }

    // the form of the patch is fixed whatever the user's git config says
    private func patch(_ arguments: [String], answers status: Int32 = 0) -> FileChanges? {
        let form = ["--literal-pathspecs", "-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--submodule=short",
                    "-U1000000", "--src-prefix=a/", "--dst-prefix=b/"]
        guard let output = git(form + arguments), output.status == 0 || output.status == status else { return nil }
        return output.status != 0 && output.stdout.isEmpty ? nil : FileChanges(output.stdout)
    }
}
#endif
