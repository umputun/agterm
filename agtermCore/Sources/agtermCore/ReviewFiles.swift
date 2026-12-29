import Foundation

/// ReviewFile is one version of a file in a folder review. Its bytes are written beside the review before a page shows
/// them, so a note stays on what the user saw.
public struct ReviewFile: Codable, Equatable, Sendable {
    /// path is relative to the reviewed folder.
    public let path: String
    public let version: Int
    let bytes: Int
    /// content is where the file as it was read is, on the machine that keeps the review.
    public let content: String
    /// problem says why the file has nothing to show; it can still have a note on the whole of it.
    public let problem: String?
}

/// ReviewReading is what a page needs of a folder review's files, sent with each request for one and once what it shows
/// changed. A later one replaces it, and the read an earlier one began is dropped.
public struct ReviewReading: Codable, Equatable, Sendable {
    public let number: Int
    /// kept are the versions the page still has, shown or not.
    public let kept: Set<Int>
    /// pending are the versions of notes the review has not taken yet.
    public let pending: Set<Int>
    /// editing is the version with an open editor.
    public let editing: Int?

    public init(number: Int, kept: Set<Int>, pending: Set<Int> = [], editing: Int? = nil) {
        self.number = number
        self.kept = kept.union(pending).union(editing.map { [$0] } ?? [])
        self.pending = pending
        self.editing = editing
    }
}

/// ReviewFiles are the versions of files one folder review has on disk, each in a numbered folder. One is kept while a
/// page shows it or a card or a note is about it: then it is the file's copy, and the only version the review shows.
public final class ReviewFiles: Sendable {
    /// maxBytes bounds the copies together, with the versions on a page. One shown while they are full takes no note.
    static let maxBytes = 64 << 20

    private struct Version {
        let file: ReviewFile
        /// content is nil for a file without lines, and for one saved by an earlier run until it is asked for.
        var content: ReviewContent?
        /// hasRoom is false for a version shown while the copies are full, which no note can go on.
        var hasRoom = true
    }

    /// Reader is one page, or a command, with its newest reading and the versions it has.
    private struct Reader {
        var reading = ReviewReading(number: 0, kept: [])
        var kept: Set<Int> = []
    }

    private struct State {
        var versions: [Int: Version] = [:]
        var last = 0
        var readers: [UUID: Reader] = [:]
        var copies: [String: Int] = [:]
        /// saved are the versions the review's file on disk names, which outlive a draft the disk refused.
        var saved: Set<Int> = []
        var isEnded = false

        // the versions nothing needs any more
        mutating func sweep() -> [Int] {
            let kept = readers.values.reduce(into: saved.union(copies.values)) { $0.formUnion($1.kept) }
            let gone = isEnded ? Array(versions.keys) : versions.keys.filter { !kept.contains($0) }
            for version in gone { versions[version] = nil }
            return gone
        }

        func refusal(of version: Int) -> String? {
            guard let found = versions[version] else { return gone }
            if let copy = copies[found.file.path] { return copy == version ? nil : "\(found.file.path) has a note on another version, show it again" }
            return found.hasRoom ? nil : full
        }

        // what the page of `reader` shows goes once the new version stands in its place
        func hasRoom(for bytes: Int, by reader: UUID) -> Bool {
            let leaving = (readers[reader]?.kept ?? []).subtracting(readers[reader]?.reading.pending ?? []).subtracting(saved).subtracting(copies.values)
            return versions.filter { $1.hasRoom && !leaving.contains($0) }.values.reduce(bytes) { $0 + $1.file.bytes } <= ReviewFiles.maxBytes
        }
    }

    private static let gone = "the file as it was shown is gone, show it again"
    static let full = "the review's copies of its files are full (\(maxBytes >> 20) MB)"
    private static let picturesFile = "pictures.json"

    private let directory: URL
    private let state: Locked<State>

    /// directory is where review `id` of those in `reviews` has its files, a temporary folder for reviews kept in memory only.
    static func directory(of id: UUID, in reviews: URL?) -> URL {
        (reviews ?? FileManager.default.temporaryDirectory).appendingPathComponent(id.uuidString).appendingPathComponent("files", isDirectory: true)
    }

    /// init takes over the `copies` an earlier run saved in `directory` and removes what else is there.
    init(directory: URL, copies: [ReviewFile] = []) {
        self.directory = directory
        var state = State()
        for file in copies {
            state.versions[file.version] = Version(file: file)
            state.copies[file.path] = file.version
        }
        state.saved = Set(copies.map(\.version))
        state.last = copies.map(\.version).max() ?? 0
        self.state = Locked(state)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where !copies.contains(where: { String($0.version) == name }) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Reading

    /// copies are the files with a card or a note, by path.
    var copies: [ReviewFile] {
        state.withLock { state in state.copies.values.compactMap { state.versions[$0]?.file } }.sorted { $0.path < $1.path }
    }

    func copy(_ path: String) -> ReviewFile? { state.withLock { state in state.copies[path].flatMap { state.versions[$0]?.file } } }

    /// content is the text of the copy of `path`, nil for a file without lines.
    func content(_ path: String) -> Result<ReviewContent?, ReviewEditError> {
        let found = state.withLock { state in state.copies[path].flatMap { state.versions[$0] } }
        guard let found else { return .failure(ReviewEditError(message: "the review has no copy of \(path)")) }
        if found.content != nil || Self.kind(of: found.file) != .text { return .success(found.content) }
        guard let text = text(of: found.file) else { return .failure(ReviewEditError(message: "the review's copy of \(path) cannot be read")) }
        let content = Self.content(text, path)
        state.withLock { $0.versions[found.file.version]?.content = content }
        return .success(content)
    }

    /// text is the text of `file`, nil for a picture, a PDF or a file with nothing to show.
    func text(of file: ReviewFile) -> String? {
        guard Self.kind(of: file) == .text else { return nil }
        return (try? Data(contentsOf: URL(fileURLWithPath: file.content))).map { String(decoding: $0, as: UTF8.self) }
    }

    // the name ends as the file's own, which says how it is shown
    private func content(of path: String, version: Int) -> String {
        let folder = folder(version), type = (path as NSString).pathExtension
        return folder.appendingPathComponent(type.isEmpty ? "content" : "content.\(type)").path
    }

    /// pictures is the file beside `content` with a markdown file's pictures by reference.
    public static func pictures(beside content: String) -> String { (content as NSString).deletingLastPathComponent + "/" + picturesFile }

    /// resource is what a page's channel may read at `path`: the content or the pictures of a version still kept.
    func resource(_ path: String) -> RemotePageResources.ContentResource? {
        let url = URL(fileURLWithPath: path)
        guard let version = Int(url.deletingLastPathComponent().lastPathComponent),
              let file = state.withLock({ $0.versions[version]?.file }), file.problem == nil else { return nil }
        if path == file.content { return RemotePageResources.whole(path) }
        guard path == Self.pictures(beside: file.content) else { return nil }
        // the pictures are base64 there
        return .init(path: path, maxBytes: 2 * MarkdownPage.maxImageBytes, check: .text)
    }

    private func folder(_ version: Int) -> URL { directory.appendingPathComponent(String(version), isDirectory: true) }

    private enum Kind { case text, media, none }

    private static func kind(of file: ReviewFile) -> Kind {
        guard file.problem == nil else { return .none }
        switch HtmlSource.viewing(file.path).kind {
        case .text, .markdown: return .text
        default: return .media
        }
    }

    private static func content(_ text: String, _ path: String) -> ReviewContent { .document(text, blocks: MarkdownPage.isMarkdown(path)) }

    // MARK: Writing

    /// take follows what the page of `reader` needs now; every other version it had goes.
    func take(_ reading: ReviewReading, by reader: UUID) {
        change { state in
            guard !state.isEnded, reading.number > state.readers[reader]?.reading.number ?? 0 else { return }
            state.readers[reader] = Reader(reading: reading, kept: (state.readers[reader]?.kept ?? []).intersection(reading.kept))
        }
    }

    /// known is the version of `path` that `reader` has to show whatever the file holds now: its copy, or one with a note on
    /// its way here. The reader keeps it, since the note that made it a copy may go.
    func known(_ path: String, by reader: UUID) -> ReviewFile? {
        state.withLock { state in
            let pending = state.readers[reader]?.reading.pending.filter { state.versions[$0]?.file.path == path }.max()
            guard let version = state.copies[path] ?? pending else { return nil }
            state.readers[reader]?.kept.insert(version)
            return state.versions[version]?.file
        }
    }

    /// edited is the version of `path` an editor is open on, or a note on its way here is about.
    func edited(_ path: String) -> Int? {
        state.withLock { state in
            state.readers.values.lazy.flatMap { [$0.reading.editing].compactMap(\.self) + $0.reading.pending }
                .first { state.versions[$0]?.file.path == path }
        }
    }

    /// finish lets go of all that `reader` had.
    func finish(_ reader: UUID) { change { $0.readers[reader] = nil } }

    /// write stores `data` as a new version of `path` for reading `number`, nil once a later one came or the review ended.
    /// A `problem` stands for a file that cannot be shown.
    func write(_ path: String, _ data: Data, pictures: [String: Data] = [:], problem: String? = nil, for number: Int, by reader: UUID) throws -> ReviewFile? {
        let version = state.withLock { state in
            state.last += 1
            return state.last
        }
        let file = ReviewFile(path: path, version: version, bytes: pictures.values.reduce(data.count) { $0 + $1.count },
                              content: content(of: path, version: version), problem: problem)
        do {
            try FileManager.default.createDirectory(at: folder(version), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if problem == nil { try data.write(to: URL(fileURLWithPath: file.content)) }
            if !pictures.isEmpty { try JSONEncoder().encode(pictures).write(to: folder(version).appendingPathComponent(Self.picturesFile)) }
        } catch {
            try? FileManager.default.removeItem(at: folder(version))
            throw error
        }
        let content = Self.kind(of: file) == .text ? Self.content(String(decoding: data, as: UTF8.self), path) : nil
        let isKept = state.withLock { state in
            guard !state.isEnded, state.readers[reader]?.reading.number == number else { return false }
            state.versions[version] = Version(file: file, content: content, hasRoom: state.hasRoom(for: file.bytes, by: reader))
            state.readers[reader]?.kept.insert(version)
            return true
        }
        if !isKept { try? FileManager.default.removeItem(at: folder(version)) }
        return isKept ? file : nil
    }

    // MARK: Keeping

    /// adopt makes `version` the copy of `path`, or says why it cannot.
    func adopt(_ version: Int, of path: String) -> String? {
        state.withLock { state in
            guard state.versions[version]?.file.path == path else { return Self.gone }
            if let refusal = state.refusal(of: version) { return refusal }
            state.copies[path] = version
            return nil
        }
    }

    /// refusal is why `version` cannot get a note, nil when it can.
    func refusal(of version: Int) -> String? { state.withLock { $0.refusal(of: version) } }

    /// refer drops the copies of files not in `paths`, which the cards and notes are about; on disk they stay until `save`.
    func refer(to paths: Set<String>) { state.withLock { $0.copies = $0.copies.filter { paths.contains($0.key) } } }

    /// save records that the review on disk names the copies as they are now.
    func save() { change { $0.saved = Set($0.copies.values) } }

    /// end removes everything, a version still being written included.
    func end() {
        change { $0.isEnded = true }
        try? FileManager.default.removeItem(at: directory)
    }

    /// discard is `end` for a review that never opened, whose own folder has nothing else in it.
    func discard() {
        end()
        rmdir(directory.deletingLastPathComponent().path)
    }

    @discardableResult
    private func change<T>(_ change: (inout State) -> T) -> T {
        let (result, gone) = state.withLock { state in (change(&state), state.sweep()) }
        for version in gone { try? FileManager.default.removeItem(at: folder(version)) }
        return result
    }
}

#if !os(iOS)
extension ReviewFiles {
    static func notShown(_ path: String) -> String { "no file \(path) in the folder's tree" }

    /// noted is `copy` for a command's note, which goes only on a file the tree shows.
    func noted(_ path: String, from root: String, by reader: UUID) -> Result<ReviewFile, ReviewEditError> {
        switch FileTreeReader(root: root).files([path]) {
        case .failure(let failure): .failure(ReviewEditError(message: failure.message))
        case .success([]): .failure(ReviewEditError(message: Self.notShown(path)))
        case .success: copy(path, from: root, by: reader)
        }
    }

    /// copy reads `path` as it is now in the folder at `root` for `reader`, or says why it cannot.
    func copy(_ path: String, from root: String, by reader: UUID) -> Result<ReviewFile, ReviewEditError> {
        func failed(_ message: String) -> Result<ReviewFile, ReviewEditError> { .failure(ReviewEditError(message: message)) }
        guard let located = FileTreeReader(root: root).locate(path) else { return failed("no file \(path) in the folder") }
        guard BoundedFile.stamp(path: located) != nil else { return failed("\(path) cannot be read") }
        take(ReviewReading(number: 1, kept: []), by: reader)
        do {
            return try read(path, at: located, root: root, for: 1, by: reader).map(Result.success) ?? failed("the review ended")
        } catch {
            return failed("\(path) could not be copied: \(error.localizedDescription)")
        }
    }

    /// read writes the file `located`, which is `path` in the folder at `root`, as a new version.
    func read(_ path: String, at located: String, root: String, for number: Int, by reader: UUID) throws -> ReviewFile? {
        func none(_ problem: String) throws -> ReviewFile? { try write(path, Data(), problem: problem, for: number, by: reader) }
        guard let resource = RemotePageResources.whole(located) else { return try none("The file cannot be read") }
        let data: Data
        switch BoundedFile.read(path: resource.path, maxBytes: resource.maxBytes) {
        case .success(let read): data = read
        case .failure(.tooLarge): return try none("The file is over \(resource.maxBytes >> 20) MB, too large to show")
        case .failure(.unreadable): return try none("The file cannot be read")
        }
        switch resource.check {
        case .pdf where !PdfPage.isPdf(data): return try none("Not a PDF file")
        case .picture where ImagePage.mimeType(sniffing: data) == nil: return try none("Not a PNG, JPEG, GIF or WebP picture")
        case .pdf, .picture: return try write(path, data, for: number, by: reader)
        case .text: break
        }
        guard let text = TextPage.validate(data) else { return try none("Not a UTF-8 text file") }
        let pictures = MarkdownPage.isMarkdown(path) ? ReviewSource.pictures(of: text, located, root: root) : [:]
        return try write(path, Data(text.utf8), pictures: pictures, for: number, by: reader)
    }
}
#else
extension ReviewFiles {
    func noted(_: String, from _: String, by _: UUID) -> Result<ReviewFile, ReviewEditError> { .failure(ReviewEditError(message: "no folders here")) }
}
#endif
