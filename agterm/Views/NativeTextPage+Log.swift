import AppKit
import agtermCore

// MARK: - followed logs

/// A log page shows its follower's reads: a read that only added text is one edit of the shown text, anything else is
/// laid out whole. An edit waits while a paint or a layout is on its way, whose end compares again.
extension NativeTextPage: LogRenderer {
    var following: Bool { follower?.following == true }

    /// startFollower gives a log page its follower, whose first load the page's own read starts.
    func startFollower() {
        guard let log = overlay.textLog, let reads else { return }
        let follower = LogFollower(path: path, log: log, following: overlay.logState?.following ?? log.follow, pageID: id, sink: sink,
                                   renderer: self, read: reads.log)
        self.follower = follower
        bar.following = follower.following
        textView.sticksToEnd = follower.following
        textView.onUserScroll = { [weak self] in self?.userScrolled() }
        follower.updateLoop()
    }

    func loadLog() {
        rebuilding = false
        layLog(place: shown == nil ? .initial : .keep, read: true)
    }

    // `start` is the style the text opens in, carried over from a line that left the tail
    private func layLog(place: NativeTextView.Place, read: Bool, from start: TextStyle = TextStyle()) {
        let text = follower?.text, path = path, load = load
        Task { [weak self] in
            let document = await Task.detached(priority: .userInitiated) { NativeTextDocument(log: text, path: path, from: start) }.value
            guard let self, load == self.load else { return }
            install(document, load: load, place: place, read: read)
        }
    }

    func updateLog() {
        guard let follower else { return }
        paintNotes(follower.report)
        guard !busy, !painting, !rebuilding, let shown, follower.text != shown.document.log else { return }
        let old = shown.document.log
        keptFrom = nil
        var start = TextStyle()
        if case .append(let dropped, let raw) = LogTail.edit(from: old?.snapshot, stamp: old?.stamp, to: follower.snapshot,
                                                             stamp: follower.text?.stamp), let log = follower.text {
            if let append = shown.document.appending(raw, dropped: dropped, log: log, path: path) {
                return show(append, load: shown.load)
            }
            keptFrom = shown.document.cut(dropping: dropped)
            if let keptFrom { start = shown.document.styled.style(at: keptFrom) }
        }
        rebuilding = true
        load += 1
        layLog(place: .keep, read: false, from: start)
    }

    private func show(_ append: NativeTextDocument.Append, load: Int) {
        document = append.document
        shown = (append.document, load)
        textView.append(NativeTextDocument.draw(append.tail, theme), cut: append.cut, lines: append.document.lines)
        guard !query.isEmpty else { return }
        found.current = currentMatch
        let text = append.document.plain as NSString
        found.apply(cut: append.cut, appendedFrom: text.length - (append.tail.plain as NSString).length, in: text)
        currentMatch = found.current ?? pick()
        paintMatches()
        paintBar()
        reportSearch()
    }

    private func paintNotes(_ report: TextLogReport) {
        bar.notes = [(report.clipped, "first line clipped"), (report.waiting, "waiting for file"), (report.unreadable, "unreadable data")]
            .filter(\.0).map(\.1).joined(separator: " · ")
    }

    // MARK: following

    /// setFollowing is the user's or a search step's change: the follower takes it before the model does.
    func setFollowing(_ value: Bool) {
        follower?.scrolled(following: value, top: nil)
        followingChanged()
    }

    func setLogFollowing(_: Bool) { followingChanged() }

    /// takeFollowing takes the model's value, from a task since a pause can write the model back.
    func takeFollowing() {
        guard let follower, let state = overlay.logState, state.following != follower.following else { return }
        Task { [weak self] in
            guard let self, let state = overlay.logState else { return }
            follower.setFollowing(state.following)
            followingChanged()
        }
    }

    // a pause freezes what is on screen, so newer text still on its way to it is dropped; a load of its own is not
    private func followingChanged() {
        guard let follower, bar.following != follower.following else { return }
        bar.following = follower.following
        textView.sticksToEnd = follower.following
        guard !follower.following, !busy, let shown, follower.text != shown.document.log else { return }
        follower.withdraw(to: shown.document.log)
        paintNotes(follower.report)
        guard rebuilding else { return }
        rebuilding = false
        load += 1
        guard pending != nil else { return }
        pending = nil
        document = shown.document
        documentLoad = shown.load
        render()
    }

    func userScrolled() {
        if textView.atEnd != following { setFollowing(textView.atEnd) }
    }

    /// logKey takes the keys only a log page has.
    func logKey(_ key: String) -> Bool {
        switch key {
        case "F": setFollowing(!following)
        case "G", String(UnicodeScalar(NSEndFunctionKey)!):
            setFollowing(true)
            textView.scrollToEnd()
        case "g", String(UnicodeScalar(NSHomeFunctionKey)!):
            setFollowing(false)
            textView.scrollToTop()
        default: return false
        }
        return true
    }
}
