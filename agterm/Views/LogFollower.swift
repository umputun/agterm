import Foundation
import agtermCore

/// LogRenderer draws a log page from its follower's last read: the web document on the phone, the native page on the Mac.
@MainActor
protocol LogRenderer: AnyObject {
    /// loadLog builds the page whole, and calls the follower's `rendererReady` once it can take updates.
    func loadLog()
    /// updateLog shows a newer read, or only its notes.
    func updateLog()
    func setLogFollowing(_ following: Bool)
}

/// LogFollower keeps a log page's view of its file. While the page follows and is shown it checks the file by path once
/// a second and reads its end only when it changed, so a rotated, truncated or recreated log is picked up by the next
/// check; it keeps the last snapshot and the paused scroll offset for a rebuilt document, and reports to its sink.
@MainActor
final class LogFollower {
    /// Reader reads `path`'s last lines, nil when the file still has the given stamp. It runs off the main actor and
    /// may suspend: a replica page's reader waits on its channel.
    typealias Reader = @Sendable (String, Int, BoundedFile.FileStamp?) async -> Result<TextProbe.LogRead?, TextProbe.Failure>

    /// Shift is how the text a push carries relates to what the page shows: `dropped` lines left its front, `cut`
    /// when the new start falls inside a line, `replaced` when the file is not the one the page's text came from.
    struct Shift: Equatable {
        var dropped = 0
        var cut = false
        var replaced = false
    }

    /// Text is a log's end as one read returned it, with the stamp the file had then.
    struct Text: Equatable, Sendable {
        let snapshot: LogTail.Snapshot
        let stamp: BoundedFile.FileStamp
    }

    let path: String
    let tail: Int
    /// text is the last read that returned text; a missing file or a binary end keeps it.
    private(set) var text: Text?
    var snapshot: LogTail.Snapshot? { text?.snapshot }
    private(set) var report = TextLogReport()
    private(set) var following: Bool
    /// anchor is the scroll offset the page last reported while paused.
    private(set) var anchor: Double?
    /// onScreen gates the ticks with `following`; coming back on screen ticks at once.
    var onScreen = true { didSet { if onScreen != oldValue { updateLoop() } } }

    private let pageID: UUID
    private weak var sink: (any HtmlPageSink)?
    private weak var renderer: (any LogRenderer)?
    private let read: Reader
    private let interval: Duration
    /// stamp is the file's at the last read that found it, text or not, nil while it is missing.
    private(set) var stamp: BoundedFile.FileStamp?
    // bumped by every read, so only the newest read lands
    private var readSequence = 0
    // bumped by a pause, so no tick lands on the view a user scrolled into; a document build is never dropped by it
    private var pauseEpoch = 0
    // bumped by every document build and by stop, so a slow build cannot replace a newer one
    private var documentLoad = 0
    // set from a document build until its renderer reports ready: ticks wait and nothing is pushed, since the old
    // document or a renderer not yet defined would drop it, and the ready report delivers the latest state instead
    private var documentPending = false
    private var loop: Task<Void, Never>?

    init(path: String, log: TextLog, following: Bool, pageID: UUID, sink: (any HtmlPageSink)?,
         renderer: any LogRenderer, interval: Duration = .seconds(1), read: @escaping Reader = LogFollower.fileReader) {
        self.path = path
        tail = log.tail
        self.following = following
        self.pageID = pageID
        self.sink = sink
        self.renderer = renderer
        self.interval = interval
        self.read = read
    }

    /// loadDocument builds the page from a fresh read, or from the cached snapshot and anchor when `fresh` is false:
    /// an explicit reload reads the file again, a theme change redraws what is shown. A read that failed after the
    /// open was accepted shows an empty page marked waiting or unreadable, which the next good read fills. `prepare`
    /// runs first, with ticks already held, so a caller can read the old page before anything replaces it.
    func loadDocument(fresh: Bool, prepare: (@MainActor () async -> Void)? = nil) {
        documentLoad += 1
        documentPending = true
        let load = documentLoad
        Task { [weak self] in
            await prepare?()
            guard let self, load == documentLoad else { return }
            if fresh || snapshot == nil { await refresh() }
            guard load == documentLoad else { return }
            renderer?.loadLog()
        }
    }

    /// setFollowing takes the model's value: the page's bar follows it, a pause drops any read in flight, and a
    /// resume ticks at once.
    func setFollowing(_ value: Bool) {
        guard value != following else { return }
        // a pause from control or the model freezes the view where it is, not where an earlier scroll left it
        if !value { anchor = nil }
        applyFollowing(value)
        if !documentPending { renderer?.setLogFollowing(value) }
    }

    /// scrolled takes the page's report of a user scroll: its offset, and whether it now sits at the bottom. The
    /// follower takes the change before the model does, so a read already in flight cannot replace a frozen view.
    func scrolled(following value: Bool, top: Double?) {
        anchor = top
        guard value != following else { return }
        applyFollowing(value)
        sink?.setTextLogFollowing(pageID, following: value)
    }

    /// rendererReady takes the new document's report that it can take updates, and hands it the latest state, which a
    /// read during the build may have changed.
    func rendererReady() {
        guard documentPending else { return }
        documentPending = false
        renderer?.updateLog()
        renderer?.setLogFollowing(following)
    }

    /// withdraw goes back to `shown`, the read the page shows, when a pause keeps a newer one off it, so the report
    /// describes what is on screen and the next tick reads the file again.
    func withdraw(to shown: Text?) {
        text = shown
        stamp = shown?.stamp
        report.lines = shown?.snapshot.lines ?? 0
        report.clipped = shown?.snapshot.clipped ?? false
        sink?.setTextLogReport(pageID, report)
    }

    /// tick checks the file once and shows a change unless a newer read or a pause overtook it. A page that left its
    /// slot, or whose document is being rebuilt, reads nothing.
    func tick() async {
        guard !documentPending, sink?.pageShown(pageID) == true else { return }
        readSequence += 1
        let mine = readSequence, epoch = pauseEpoch
        let result = await readLog(unchangedFrom: stamp)
        guard mine == readSequence, epoch == pauseEpoch else { return }
        apply(result)
    }

    /// stop ends the ticks and drops every read and build in flight.
    func stop() {
        loop?.cancel()
        loop = nil
        readSequence += 1
        pauseEpoch += 1
        documentLoad += 1
    }

    private func applyFollowing(_ value: Bool) {
        following = value
        if !value { pauseEpoch += 1 }
        updateLoop()
    }

    // a forced read: it replaces the cache even when the file is unchanged, and no tick runs beside it
    private func refresh() async {
        readSequence += 1
        let mine = readSequence
        let result = await readLog(unchangedFrom: nil)
        guard mine == readSequence else { return }
        apply(result)
    }

    /// fileReader reads a local file on a detached task, never on the caller's actor.
    nonisolated static let fileReader: Reader = { path, tail, stamp in
        await Task.detached(priority: .utility) { TextProbe.loadLog(path: path, tail: tail, unchangedFrom: stamp) }.value
    }

    private func readLog(unchangedFrom: BoundedFile.FileStamp?) async -> Result<TextProbe.LogRead?, TextProbe.Failure> {
        await read(path, tail, unchangedFrom)
    }

    private func apply(_ result: Result<TextProbe.LogRead?, TextProbe.Failure>) {
        switch result {
        case .success(nil):
            return
        case .success(let read?):
            // a binary end keeps its stamp, so the next tick skips an unchanged file instead of reading it again
            stamp = read.stamp
            guard let shown = read.snapshot else {
                var next = report
                next.unreadable = true
                next.waiting = false
                return publish(next, push: next != report)
            }
            text = Text(snapshot: shown, stamp: read.stamp)
            publish(TextLogReport(lines: shown.lines, clipped: shown.clipped), push: true)
        case .failure:
            stamp = nil
            var next = report
            next.waiting = true
            next.unreadable = false
            publish(next, push: next != report)
        }
    }

    private func publish(_ next: TextLogReport, push shouldPush: Bool) {
        report = next
        sink?.setTextLogReport(pageID, next)
        if shouldPush, !documentPending { renderer?.updateLog() }
    }

    /// shift compares two snapshots of one file by their start offsets, counting the line feeds in the bytes the
    /// newer one no longer shows; another file, a shrunk one or a start that moved back is a replacement.
    static func shift(from old: LogTail.Snapshot?, stamp oldStamp: BoundedFile.FileStamp?, to new: LogTail.Snapshot?,
                      stamp newStamp: BoundedFile.FileStamp?) -> Shift {
        guard let old, let new, old != new || oldStamp != newStamp else { return Shift() }
        guard let oldStamp, let newStamp, oldStamp.device == newStamp.device, oldStamp.inode == newStamp.inode,
              newStamp.size >= oldStamp.size, new.startOffset >= old.startOffset else { return Shift(replaced: true) }
        let bytes = Array(old.text.utf8)
        let gone = min(new.startOffset - old.startOffset, bytes.count)
        guard gone < bytes.count else {
            let unterminated = bytes.last.map { $0 != lineFeed && $0 != carriageReturn } ?? false
            return Shift(dropped: lineBreaks(bytes, before: bytes.count) + (unterminated ? 1 : 0))
        }
        return Shift(dropped: lineBreaks(bytes, before: gone), cut: gone > 0 && !breakEnds(bytes, at: gone))
    }

    private static let lineFeed: UInt8 = 0x0A
    private static let carriageReturn: UInt8 = 0x0D

    // LF, CRLF and a lone CR are each one break, as the page counts lines once it normalizes them
    private static func lineBreaks(_ bytes: [UInt8], before end: Int) -> Int {
        (0..<end).reduce(0) { $0 + (bytes[$1] == lineFeed || isLoneCR(bytes, $1) ? 1 : 0) }
    }

    private static func breakEnds(_ bytes: [UInt8], at index: Int) -> Bool {
        bytes[index - 1] == lineFeed || isLoneCR(bytes, index - 1)
    }

    private static func isLoneCR(_ bytes: [UInt8], _ index: Int) -> Bool {
        bytes[index] == carriageReturn && (index + 1 == bytes.count || bytes[index + 1] != lineFeed)
    }

    func updateLoop() {
        let run = following && onScreen
        guard run != (loop != nil) else { return }
        loop?.cancel()
        loop = nil
        guard run else { return }
        let interval = interval
        loop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    guard let follower = self else { return }
                    await follower.tick()
                }
                try? await Task.sleep(for: interval)
            }
        }
    }
}
