import agtermCore
import Foundation
import Observation

/// PhoneFiles is a Files page on the phone: the folder's tree as a list, and the picked file in front of it. A folder
/// review keeps one web page for the whole visit, which draws a text with its cards, or the cards alone over the list, a
/// picture or a file's changes.
@MainActor
@Observable
final class PhoneFiles {
    /// Front is the file in front of the list.
    struct Front {
        let path: String
        var isReady = false
        /// inReview is true for a text the review's own page draws.
        var inReview = false
        /// message says why there is nothing to show.
        var message: String?
        /// changeNote is what the file's changes cannot show as lines.
        var changeNote: String?
        /// isCopy is true for a version with a card or a note, which the review shows whatever the file holds now.
        var isCopy = false
    }

    struct LeftOff: Equatable {
        let root: String
        let selected: String?
    }

    private struct Showing: Equatable {
        let path: String
        let entry: FileTreeListing.Entry?
        let base: FileTreeListing.Base?
        let showsDiff: Bool
        let isNoted: Bool
    }

    private struct Found {
        var file: String?
        var changes: FileChanges?
        var copied: FolderAnswer.Copied?
        var problem: String?
    }

    private(set) var root: String
    private(set) var tree = FileTree()
    private(set) var branch: String?
    private(set) var worktrees: [FileTreeListing.Worktree] = []
    private(set) var base: FileTreeListing.Base?
    private(set) var note: String?
    private(set) var refusal: String?
    private(set) var isGit = true
    private(set) var showsIgnored = false
    private(set) var showsDiff = false
    /// notes counts a folder review's notes on each file.
    private(set) var notes: [String: Int] = [:]
    private(set) var isWriting = false
    private(set) var front: Front?
    /// file is the front file's own page, nil for a text the review's page draws.
    private(set) var file: PhoneFilePage?
    private(set) var scrollRequest = 0
    /// isFiltering is whether the filter field has the keyboard.
    var isFiltering = false

    private weak var host: PanePages?
    private weak var phone: PhonePage?
    private let id: UUID
    private let link: HtmlReplicaLink
    private let build: @MainActor (HtmlOverlay, any HtmlPageSink, HtmlReplicaLink) -> HtmlOverlayPage
    private var bridge: ReviewPageBridge? { phone?.view?.reviewPage }
    fileprivate var overlay: HtmlOverlay? { phone?.overlay }
    @ObservationIgnored private var review: ReviewModel?
    @ObservationIgnored private var source: ReviewSource?
    @ObservationIgnored private var versions: ReviewVersions?
    /// isRead is true once the tree is the folder's, not a review's copies alone.
    @ObservationIgnored private var isRead = false
    @ObservationIgnored private var appliedRevision: Int
    @ObservationIgnored private var opened: FolderAnswer.Opened?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var openedFolder: String?
    @ObservationIgnored private var left: (path: String, text: PresentationTextState?)?
    @ObservationIgnored private var last: LeftOff?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var onScreen = false
    /// listing counts the reads of the folder, so an older answer is dropped.
    @ObservationIgnored private var listing = 0
    @ObservationIgnored private var listed = false
    @ObservationIgnored private var version: Int?
    @ObservationIgnored private var next: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// picks counts what was asked of the page, so a slower answer to an earlier one is dropped.
    @ObservationIgnored private var picks = 0
    @ObservationIgnored private var opening: (showing: Showing, task: Task<Void, Never>)?
    @ObservationIgnored private var showing: Showing?
    @ObservationIgnored private var stamp: BoundedFile.FileStamp?
    /// parked is the file's own page while its changes stand in its place.
    @ObservationIgnored private var parked: PhoneFilePage?
    @ObservationIgnored private var wanted: (path: String, target: ReviewModel.Target, writes: Bool)?
    @ObservationIgnored private var moves = 0 { didSet { bridge?.isMoving = moves > 0 } }

    init(_ phone: PhonePage, root: String, link: HtmlReplicaLink, host: PanePages,
         build: @escaping @MainActor (HtmlOverlay, any HtmlPageSink, HtmlReplicaLink) -> HtmlOverlayPage) {
        (self.phone, self.host, self.root, self.link, self.build) = (phone, host, root, link, build)
        id = phone.id
        appliedRevision = phone.overlay.reloadRevision
    }

    /// leftOff is where the user is while the list is in front.
    var leftOff: LeftOff? { listed && front == nil ? LeftOff(root: root, selected: tree.selected) : nil }

    /// start reads the folder, once the page's own web view stands. `last` is where a lost connection left the user.
    func start(from last: LeftOff?) {
        self.last = last
        bridge?.folder = self
        locate(nil)
    }

    func close() {
        guard !closed else { return }
        closed = true
        next?.cancel()
        endOpening()
        versions?.close()
        file?.close()
        parked?.close()
        (file, parked) = (nil, nil)
    }

    // MARK: - what the page model tells

    func apply(_ overlay: HtmlOverlay) {
        file?.apply(overlay)
        guard overlay.reloadRevision != appliedRevision else { return }
        appliedRevision = overlay.reloadRevision
        if let bridge, review == nil || bridge.hasFailed {
            bridge.load()
            if front == nil { Task { await emptyPage() } }
        }
        locate(started ? root : nil)
    }

    func applyTheme(_ theme: HtmlOverlayTheme) {
        for view in [file?.view, parked?.view].compactMap(\.self) {
            view.webView.overrideUserInterfaceStyle = theme.dark ? .dark : .light
            view.applyTheme(theme)
        }
    }

    func setOnScreen(_ onScreen: Bool) {
        let was = self.onScreen
        self.onScreen = onScreen
        file?.view.setOnScreen(onScreen)
        if !onScreen {
            next?.cancel()
            isFiltering = false
            file?.view.webView.endEditing(true)
        } else if !was, listed {
            list()
        }
    }

    // MARK: - the folder

    private func ask(_ request: FolderRequest) async -> FolderAnswer {
        do {
            return try await link.folder(request)
        } catch PageServeClient.Failure.refused(let reason) {
            return .failed(reason)
        } catch {
            return .failed(OverlayHtmlError.folderUnread)
        }
    }

    private func locate(_ wanted: String?) {
        listing += 1
        next?.cancel()
        let listing = listing
        reading = Task { [weak self] in
            if let bridge = self?.bridge, await !bridge.ready() { return }
            guard let answer = await self?.ask(.open(root: wanted)), let self, listing == self.listing, !closed else { return }
            guard case .opened(let opened) = answer else { return failed(answer, after: .zero) }
            if !started { start(opened) }
            self.opened = opened
            worktrees = opened.worktrees
            if branch == nil { branch = opened.worktrees.first { $0.path == root }?.branch }
            list()
        }
    }

    private func start(_ opened: FolderAnswer.Opened) {
        started = true
        root = opened.root
        let start = opened.start
        guard let state = start.state else {
            openedFolder = start.folder
            tree.restore(start.place, folder: start.folder)
            showsIgnored = start.place.ignored
            // a review nobody has answered yet opens on the first of its cards
            if let review, review.draft.revision == 0, let card = source?.review.firstCard, let path = card.anchor.path {
                wanted = (path, .card(card.id), false)
            }
            return
        }
        var place = FilePlaces.Place()
        (place.open, place.selected) = (state.open, state.selected)
        tree.restore(place, narrowed: state.narrowed)
        (showsIgnored, showsDiff) = (state.ignored, state.diff)
        // beside a selected folder the Mac keeps the last file, which is not where the user is
        left = state.shown.flatMap { $0 == state.selected ? ($0, start.text) : nil }
        // the Mac opens the selected file when it takes the page over, which is no pick of the user's
        if last == LeftOff(root: root, selected: state.selected) { left = nil }
    }

    private func list() {
        guard opened != nil else { return }
        listing += 1
        next?.cancel()
        let listing = listing, shown = front?.path, open = state().listed
        let isCut = open.count < tree.open.count
        let scope = FileTreeListing.Scope(open: open, whole: !tree.filter.isEmpty, ignored: showsIgnored)
        let request = FolderRequest.list(root: root, scope: scope, known: version, shown: shown)
        reading = Task { [weak self] in
            let began = ContinuousClock.now
            guard let answer = await self?.ask(request) else { return }
            guard case .listed(let newest, let found, let stamp) = answer, answer.unread(listed: self?.isRead == true) == nil else {
                guard let self, listing == self.listing, !closed else { return }
                return failed(answer, after: ContinuousClock.now - began)
            }
            let nodes = await Self.nodes(found)
            guard let self, listing == self.listing, !closed else { return }
            refresh(after: ContinuousClock.now - began)
            // the text a note is being written on stays, and so does its row
            if versions?.isHeld == true { return }
            // one still opening has no text yet that could be old
            if shown != nil, shown == front?.path, showing?.path == shown, !showsCopy, stamp != self.stamp {
                if opening != nil { endOpening() }
                showing = nil
            }
            if let found, let nodes {
                (version, isRead) = (newest, newest > 0)
                take(found, nodes)
                if isCut, !isGit || showsIgnored { note = "too many open folders, some are shown empty" }
            }
            reportLoaded()
            // the filter was typed while only the open folders were being read
            if !isGit, !scope.whole, !tree.filter.isEmpty { list() } else { settle() }
        }
    }

    // a listing started meanwhile replaces the one waited for
    private func finishReading() async {
        var waited = -1
        while waited != listing {
            waited = listing
            await reading?.value
        }
    }

    @concurrent
    private nonisolated static func nodes(_ listing: FileTreeListing?) async -> FileTree.Nodes? { listing.map(FileTree.Nodes.init) }

    private func take(_ found: FileTreeListing, _ nodes: FileTree.Nodes) {
        (branch, base, note, isGit) = (found.branch, found.base, found.note, found.isGit)
        let selected = tree.selected
        tree.take(nodes)
        guard !listed else { return }
        listed = true
        if let openedFolder, tree.selected != selected { tree.select(openedFolder) }
        scrollRequest += 1
        if let wanted { return jump(to: wanted.target, writes: wanted.writes, byUser: false) }
        if let left, tree.entry(left.path)?.kind == .file { open(left.path) }
    }

    private func failed(_ answer: FolderAnswer, after spent: Duration) {
        let message = answer.unread(listed: isRead) ?? OverlayHtmlError.folderUnread
        guard listed else { return host?.setHtmlLoadState(id, state: .failed, error: message) ?? () }
        refresh(after: spent)
        // the next listing that works replaces the line
        version = nil
        note = "\(message); the list is old"
        reportLoaded()
    }

    // a list that can be read does not hide that the review's page failed
    private func reportLoaded() {
        if bridge?.hasFailed != true { host?.setHtmlLoadState(id, state: .loaded, error: nil) }
    }

    // a slow repository is asked less often, and a page nobody can see not at all
    private func refresh(after spent: Duration) {
        next?.cancel()
        guard onScreen, !closed else { return }
        next = Task { [weak self] in
            try? await Task.sleep(for: max(.seconds(2), spent * 10))
            if !Task.isCancelled { self?.list() }
        }
    }

    // a refresh keeps what is on its way or shown unless it would be read differently now
    private func settle() {
        report()
        guard let path = front?.path else { return }
        if tree.lacks(path) || tree.entry(path)?.kind == .folder { return back() }
        read()
    }

    private func report() {
        guard started, !closed else { return }
        let state = state()
        host?.change(id) { $0.folderState = state }
    }

    private func remember(_ change: FilePlaces.Change) {
        host?.change(id) { $0.folderChange = $0.folderChange?.then(change) ?? change }
    }

    private func state() -> FolderState {
        var state = FolderState(root: root)
        (state.open, state.selected, state.kind) = (tree.open, tree.selected, tree.selected.flatMap(tree.entry)?.kind)
        state.narrowed = tree.base.isEmpty ? nil : tree.base
        (state.ignored, state.diff) = (isGit && showsIgnored, isGit && showsDiff)
        (state.shown, state.showsChanges) = (front?.path, front != nil && phone?.overlay.showsChanges == true)
        state.base = base.flatMap { $0.main ?? $0.commit.map { _ in "HEAD" } }
        state.error = front?.message
        return state
    }

    // MARK: - the list

    func tapped(_ row: FileTree.Row) {
        picks += 1
        refusal = nil
        tree.select(row.path)
        if row.kind == .folder { return setOpen { $0.setOpen(row.path, !row.isOpen) } }
        isFiltering = false
        remember(.init(selected: row.path))
        open(row.path)
    }

    /// narrow takes an empty `folder` for the whole tree.
    func narrow(to folder: String) { setOpen(remembered: false) { $0.narrow(to: folder) } }

    private func setOpen(remembered: Bool = true, _ change: (inout FileTree) -> Void) {
        picks += 1
        let before = tree.open
        change(&tree)
        let after = tree.open
        if remembered { remember(.init(opened: after.subtracting(before), closed: before.subtracting(after), selected: tree.selected)) }
        // outside git, and in an ignored folder, a folder is read once it opens
        if !isGit || showsIgnored, !after.isSubset(of: before) { list() }
        report()
    }

    func toggleIgnored() {
        guard isGit else { return }
        picks += 1
        showsIgnored.toggle()
        remember(.init(ignored: showsIgnored))
        report()
        list()
    }

    func filter(_ text: String) {
        let text = String(text.prefix(TextSearch.maxQuery)), began = tree.filter.isEmpty
        guard text != tree.filter else { return }
        picks += 1
        tree.setFilter(text)
        if !isGit, began || text.isEmpty { list() }
        report()
    }

    /// show moves the page to another worktree of the repository, at the same place in it.
    func show(_ worktree: FileTreeListing.Worktree) {
        guard worktree.path != root, front == nil else { return }
        picks += 1
        var place = FilePlaces.Place()
        (place.open, place.selected) = (tree.open, tree.selected)
        root = worktree.path
        (opened, version, listed, openedFolder, left) = (nil, nil, false, nil, nil)
        tree = FileTree()
        tree.restore(place)
        (branch, base, note, refusal, isGit) = (worktree.branch, nil, nil, nil, true)
        host?.setHtmlLoadState(id, state: .loading, error: nil)
        report()
        locate(root)
    }

    // MARK: - the file in front

    /// back takes the file away from the list, once a note on it is safe.
    func back() {
        guard front != nil else { return }
        picks += 1
        let pick = picks
        Task {
            moves += 1
            defer { moves -= 1 }
            guard await leave(), pick == picks, !closed else { return }
            endOpening()
            await emptyPage()
            guard pick == picks, !closed else { return }
            closeFile()
        }
    }

    private func closeFile() {
        endOpening()
        clear()
        (front, stamp, showing) = (nil, nil, nil)
        versions?.fileGone()
        report()
        list()
    }

    // what is reported of the text goes with it, so none of it reads as the next file's
    private func clear() {
        file?.close()
        parked?.close()
        (file, parked) = (nil, nil)
        host?.change(id) { $0.pick(nil) }
        host?.setHtmlPage(id, nil)
    }

    // the review's page without a file, which the list has over it
    private func emptyPage() async {
        guard let bridge, let source else { return }
        _ = await bridge.show(source, ReviewPageFile(), shown: { [weak self] in self?.versions?.fileGone() })
    }

    // the text a note is written on goes only once the machine with the folder has the note
    private func leave() async -> Bool {
        guard let bridge, let versions else { return true }
        guard await bridge.leaveFile() else { return false }
        return await versions.settle()
    }

    /// go moves the tree to `path` and shows it, or says why it cannot. The page stays as it is until the path is found.
    private func go(to path: String, byUser: Bool) async -> String? {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        picks += 1
        let pick = picks
        if !listed { await finishReading() }
        guard pick == picks, opened != nil else { return OverlayHtmlError.folderMoved }
        moves += 1
        defer { moves -= 1 }
        if path != front?.path, front != nil, await !leave() { return TextChangesFailure.unsaved.message }
        guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        let answer = await ask(.find(root: root, path: path))
        guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        if case .failed(let message) = answer { return message }
        guard case .found(let entry) = answer, let found = entry else { return OverlayHtmlError.notInFolder(path) }
        tree.setFilter("")
        tree.openParents(of: path)
        let showsMore = isGit && found.isIgnored && !showsIgnored
        if showsMore { showsIgnored = true }
        if tree.entry(path)?.kind != found.kind {
            list()
            await finishReading()
            guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        }
        guard tree.entry(path) != nil else { return OverlayHtmlError.notInFolder(path) }
        tree.reveal(path)
        scrollRequest += 1
        if byUser { remember(.init(selected: path, ignored: showsMore ? true : nil)) }
        if found.kind == .folder {
            if front != nil {
                await emptyPage()
                guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
                closeFile()
            }
            report()
            return nil
        }
        open(path)
        await finishOpening()
        guard pick == picks, !closed, front?.path == path else { return OverlayHtmlError.folderMoved }
        return isSettled ? nil : note ?? ReviewPageBridge.unreadable
    }

    // a file in front either shows or says why it does not
    private var isSettled: Bool { front.map { $0.isReady || $0.message != nil } ?? true }

    private func open(_ path: String) {
        refusal = nil
        if path != front?.path {
            clear()
            showing = nil
            front = Front(path: path)
        }
        report()
        read()
    }

    private func endOpening() {
        opening?.task.cancel()
        opening = nil
    }

    private func finishOpening() async {
        var waited: PhoneFilePage?
        repeat {
            while !closed, let task = opening?.task { await task.value }
            // the command after this one is for the page, which has to be there
            waited = file
            await waited?.ready()
        } while !closed && (opening != nil || waited !== file)
    }

    /// setDiff shows what changed in the file in front and in each one picked after it, or the files again.
    func setDiff(_ on: Bool) {
        guard isGit, on != showsDiff, !isWriting else { return }
        picks += 1
        showsDiff = on
        report()
        read()
    }

    // reads the file in front as it has to be shown now, unless it is
    private func read() {
        guard let path = front?.path else { return endOpening() }
        if versions?.isHeld == true { return }
        let shows = isGit && showsDiff
        let wanted = Showing(path: path, entry: tree.entry(path), base: shows ? base : nil, showsDiff: shows, isNoted: noted.contains(path))
        guard opening == nil || opening?.showing != wanted else { return }
        endOpening()
        guard wanted != showing else { return }
        let task = Task { [weak self] in
            await self?.read(wanted)
            if !Task.isCancelled { self?.opening = nil }
        }
        opening = (wanted, task)
    }

    private func read(_ wanted: Showing) async {
        let file = FolderRequest.file(root: root, path: wanted.path, showsDiff: wanted.showsDiff)
        var compared: FolderAnswer.File?
        if wanted.showsDiff {
            let answer = await ask(file)
            if Task.isCancelled || closed { return }
            if case .failed(let message) = answer { return await show(wanted, Found(problem: message), at: nil) }
            guard case .file(let found) = answer else { return }
            // changes made from a newer listing would stand under the older one's marks and base
            if found.entry != wanted.entry || found.base != wanted.base {
                version = nil
                list()
                return await finishReading()
            }
            if found.changes?.diff != nil || versions == nil {
                return await show(wanted, Found(file: found.path, changes: found.changes), at: found.stamp)
            }
            compared = found
        }
        guard let versions, wanted.isNoted || wanted.entry?.refusal == nil else {
            let answer = await ask(file)
            if Task.isCancelled || closed { return }
            if case .failed(let message) = answer { return await show(wanted, Found(problem: message), at: nil) }
            guard case .file(let found) = answer else { return }
            return await show(wanted, Found(file: found.path, changes: compared?.changes), at: found.stamp)
        }
        while true {
            let answer = await ask(versions.request(wanted.path))
            if Task.isCancelled || closed { return }
            let path = root + "/" + wanted.path
            switch answer {
            case .copied where versions.isOvertaken, .failed(PageServeFrame.cancelled): continue
            case .copied(let copied):
                versions.take(copied)
                return await show(wanted, Found(file: path, changes: compared?.changes, copied: copied, problem: copied.file.problem), at: compared?.stamp ?? copied.stamp)
            case .failed(let message): return await show(wanted, Found(file: path, problem: message), at: nil)
            default: return
            }
        }
    }

    private func show(_ wanted: Showing, _ found: Found, at stamp: BoundedFile.FileStamp?) async {
        let path = wanted.path, patch = found.changes?.diff == nil ? nil : found.changes?.patch, copied = found.copied
        let refusal = patch != nil ? nil : found.problem
            ?? (copied == nil ? wanted.entry?.refusal ?? (found.file == nil ? "Outside the folder, not shown" : nil) : nil)
        let shown = found.file ?? root + "/" + path
        var front = Front(path: path, isReady: refusal != nil, message: refusal, changeNote: found.changes?.note, isCopy: copied?.isCopy == true)
        let viewed = HtmlSource.viewing(shown), isText = [.text, .markdown].contains(viewed.viewer)
        if let bridge, let source {
            moves += 1
            defer { moves -= 1 }
            var next = source
            if refusal == nil, patch == nil, isText, let copied {
                let text = await TextPageReads.replica(copied.file.content, link: link, revision: HtmlReplicaRevision()).text()
                let pictures = viewed.viewer == .markdown ? await TextPageReads.pictures(beside: copied.file.content, link: link, revision: HtmlReplicaRevision()) : [:]
                switch text {
                case .success(let text):
                    next = ReviewSource(review: source.review, text: text, content: .document(text, blocks: viewed.viewer == .markdown),
                                        pictures: ReviewPictures(document: pictures, cards: source.pictures.cards))
                    front.inReview = true
                case .failure(let failure):
                    front.message = failure.message.replacingOccurrences(of: copied.file.content, with: path)
                }
                front.isReady = true
            }
            // a note can have come back meanwhile, and the text it is about has to stay for it
            if Task.isCancelled || closed || versions?.isHeld == true { return }
            // the page scrolls to a card by its own height, so it gets all of it before the text
            if front.inReview { self.front?.inReview = true }
            let isWanted: @MainActor () -> Bool = { [weak self] in self?.opening?.showing == wanted && self?.closed == false && self?.versions?.isHeld != true }
            let isShown = await bridge.show(next, ReviewPageFile(path: patch == nil ? path : nil, hasText: front.inReview), isWanted: isWanted, shown: { [weak self] in
                if let copied { self?.versions?.painted(copied, of: path) } else { self?.versions?.fileGone() }
            })
            guard isShown, !Task.isCancelled, !closed else { return }
        }
        (self.stamp, showing) = (stamp, wanted)
        let own: HtmlSource? = if patch != nil { .text(path: shown, line: nil) } else if front.inReview || front.message != nil { nil } else {
            isText || copied == nil ? viewed : copied.map { .viewing($0.file.content) }
        }
        place(front, own?.replicated, patch: patch, file: shown)
        showWanted()
    }

    // puts the file on screen, keeping the page it has when that shows the same thing
    private func place(_ next: Front, _ source: HtmlSource?, patch: Data?, file shown: String) {
        let isSame = next.path == front?.path
        var next = next
        if isSame, let file, let source, file.source == source, (file.patch != nil) == (patch != nil) {
            next.isReady = front?.isReady == true
            if file.stamp != stamp || file.patch != patch { file.reload(patch, at: stamp) }
            front = next
            return report()
        }
        let back = isSame && patch == nil && parked?.source == source ? parked : nil
        if isSame, patch != nil, let file, file.patch == nil {
            parked?.close()
            parked = file
            file.view.setOnScreen(false)
        } else {
            file?.close()
            if back == nil { parked?.close() }
            parked = nil
        }
        file = nil
        host?.change(id) { overlay in
            overlay.pick(source, changes: patch != nil)
            if let left, left.path == next.path, let text = left.text { overlay = AppStore.seeded(overlay, text) }
        }
        left = nil
        host?.setHtmlPage(id, HtmlPageInfo(page: shown, title: nil, canGoBack: false, canGoForward: false))
        if let back {
            file = back
            next.isReady = true
            back.view.setOnScreen(onScreen)
            if let overlay = phone?.overlay { back.apply(overlay) }
            if back.stamp != stamp { back.reload(nil, at: stamp) }
        } else if source != nil, let picked = phone?.overlay.pickedPage(state: .loading, error: nil) {
            let page = PhoneFilePage(self, stamp: stamp, patch: patch, picked, link: link, build: build)
            page.view.setOnScreen(onScreen)
            file = page
        }
        front = next
        report()
    }

    fileprivate func loaded(_ page: PhoneFilePage, _ error: String?) {
        guard page === file else { return }
        let isFirst = front?.isReady == false
        front?.isReady = true
        front?.message = error?.replacingOccurrences(of: ": \(phone?.overlay.current?.page ?? "")", with: "")
        if let overlay = phone?.overlay { page.apply(overlay) }
        report()
        if isFirst, error == nil, page.patch != nil { Task { _ = await page.view.textPage?.stepChange(forward: true) } }
    }

    fileprivate func holds(_ page: PhoneFilePage) -> Bool { page === file }

    // MARK: - a folder review

    private var noted: Set<String> {
        guard let review, let source else { return [] }
        return review.draft.paths(in: source.review)
    }

    // a copy stays as it is when the file itself changes
    private var showsCopy: Bool { versions != nil && !showsDiff && front.map { noted.contains($0.path) } == true }

    private func showWanted() {
        guard let wanted, wanted.path == front?.path, !showsDiff else { return }
        self.wanted = nil
        bridge?.go(to: wanted.target, writes: wanted.writes)
    }
}

extension PhoneFiles: ReviewPageFolder {
    func reviewRead(_ shown: ShownReview, _ model: ReviewModel) {
        (review, source) = (model, shown.source)
        versions?.close()
        versions = ReviewVersions(model, in: shown.holder) { [weak self] in await self?.ask($0) ?? .failed("the page is closed") }
        reviewChanged()
    }

    func canWrite(_ anchor: ReviewAnchor) -> Bool { versions?.canWrite(anchor) ?? false }

    func hidesNotes(of path: String?) -> Bool { versions?.hides(path) == true }

    func reviewChanged() {
        guard !closed, let review, let versions else { return }
        let counts = review.draft.notes.reduce(into: [String: Int]()) { counts, note in note.anchor.path.map { counts[$0, default: 0] += 1 } }
        if counts != notes { notes = counts }
        if isWriting != (review.editor != nil) { isWriting = review.editor != nil }
        let isFree = versions.follow(noted)
        versions.report()
        guard isFree || showing.map({ $0.isNoted != noted.contains($0.path) }) == true else { return }
        read()
        if isFree { list() }
    }

    func jump(to target: ReviewModel.Target, writes: Bool) { jump(to: target, writes: writes, byUser: true) }

    private func jump(to target: ReviewModel.Target, writes: Bool, byUser: Bool) {
        let anchor: ReviewAnchor? = switch target {
        case .card(let id): source?.review.card(id)?.anchor
        case .note(let anchor): anchor
        }
        guard let path = anchor?.path else { return }
        wanted = (path, target, writes)
        showsDiff = false
        Task { [weak self] in
            let refusal = await self?.go(to: path, byUser: byUser)
            guard let self else { return }
            guard let refusal else { return showWanted() }
            if refusal == OverlayHtmlError.folderMoved { return }
            wanted = nil
            self.refusal = refusal
        }
    }
}

extension PhoneFiles: FolderPageSteps {
    func openFile(_ path: String) async -> String? { await go(to: path, byUser: false) }

    func diff(_ mode: ControlToggleMode) async -> Result<Bool, FolderPageFailure> {
        func refused(_ message: String) -> Result<Bool, FolderPageFailure> { .failure(FolderPageFailure(message: message)) }
        if !listed { await finishReading() }
        guard !closed else { return refused(OverlayHtmlError.folderMoved) }
        guard isGit else { return refused(OverlayHtmlError.folderWithoutGit) }
        let on = mode.desiredValue(current: showsDiff), before = picks
        if on != showsDiff, let versions {
            guard !isWriting else { return refused("a note is being written, save or cancel it first") }
            guard await versions.settle() else { return refused(TextChangesFailure.unsaved.message) }
        }
        guard before == picks, !closed else { return refused(OverlayHtmlError.folderMoved) }
        setDiff(on)
        let pick = picks
        await finishOpening()
        guard pick == picks, !closed, showsDiff == on else { return refused(OverlayHtmlError.folderMoved) }
        return isSettled ? .success(on) : refused(note ?? ReviewPageBridge.unreadable)
    }
}

/// The review's own page reports here: neither its load nor its text is the folder's.
extension PhoneFiles: HtmlPageSink {
    func pageShown(_ id: UUID) -> Bool { host?.pageShown(id) == true }
    func closePageOnRequest(_ id: UUID) -> Bool { host?.closePageOnRequest(id) == true }

    func setHtmlLoadState(_ id: UUID, state: HtmlLoadState, error: String?) {
        if state == .failed { host?.setHtmlLoadState(id, state: state, error: error) }
    }

    func setHtmlPage(_: UUID, _: HtmlPageInfo?) {}
    func setTextSearch(_ id: UUID, query: String) -> Int? { host?.setTextSearch(id, query: query) }
    func setTextSearchReport(_ id: UUID, revision: Int, query: String, matches: Int, current: Int) {
        host?.setTextSearchReport(id, revision: revision, query: query, matches: matches, current: current)
    }
    func setTextChangesReport(_ id: UUID, changes: TextChanges?) { host?.setTextChangesReport(id, changes: changes) }
    func setTextFilesReport(_ id: UUID, files: TextFiles?) { host?.setTextFilesReport(id, files: files) }
    func setTextWrap(_ id: UUID, wrapped: Bool) { host?.setTextWrap(id, wrapped: wrapped) }
    func setTextExpand(_ id: UUID, expanded: Bool) { host?.setTextExpand(id, expanded: expanded) }
    func setTextLogFollowing(_: UUID, following _: Bool) {}
    func setTextLogReport(_: UUID, _: TextLogReport) {}
}

/// PhoneFilePage is a picked file's own web page, or its changes as a patch. Its load state stays here, since a file that
/// cannot be shown never fails the folder's page, and a page already replaced reports nothing.
@MainActor
final class PhoneFilePage: HtmlPageSink {
    private weak var files: PhoneFiles?
    private(set) var view: HtmlOverlayPage!
    let source: HtmlSource
    fileprivate private(set) var stamp: BoundedFile.FileStamp?
    /// patch is the changes the page shows in place of the file.
    private(set) var patch: Data?
    private var state = HtmlLoadState.loading
    /// isReady is true once the page read the file, or could not, since the last reload.
    private var isReady = false
    private var waits: [CheckedContinuation<Void, Never>] = []
    private var closed = false
    private var error: String?
    private var reloads = 0
    private var live: PhoneFiles? { files?.holds(self) == true ? files : nil }

    fileprivate init(_ files: PhoneFiles, stamp: BoundedFile.FileStamp?, patch: Data?, _ picked: HtmlOverlay, link: HtmlReplicaLink,
                     build: @MainActor (HtmlOverlay, any HtmlPageSink, HtmlReplicaLink) -> HtmlOverlayPage) {
        (self.files, self.stamp, self.patch, source) = (files, stamp, patch, picked.source)
        var link = link
        if patch != nil {
            link = HtmlReplicaLink(fetch: { [weak self] _, _ in
                let patch = self?.patch ?? Data()
                return HtmlPageResource(mimeType: "text/plain", chunks: AsyncThrowingStream { $0.yield(patch); $0.finish() })
            }, bridge: link.bridge, logTail: link.logTail)
        }
        view = build(picked, self, link)
    }

    /// ready waits until the page has loaded what it was last given, failed or closed.
    fileprivate func ready() async {
        if isReady || closed { return }
        await withCheckedContinuation { waits.append($0) }
    }

    fileprivate func close() {
        closed = true
        view.close()
        endWaits()
    }

    private func endWaits() {
        let waits = waits
        self.waits = []
        for wait in waits { wait.resume() }
    }

    /// apply passes on the part of the folder page's state that is this file's, and returns false when that is another file's.
    @discardableResult
    fileprivate func apply(_ overlay: HtmlOverlay) -> Bool {
        guard var picked = overlay.pickedPage(state: state, error: error), picked.source == source, picked.showsChanges == (patch != nil) else { return false }
        picked.reloadRevision += reloads
        view.apply(picked)
        return true
    }

    /// reload shows the file, now at `stamp`, again and keeps the place in it.
    fileprivate func reload(_ patch: Data?, at stamp: BoundedFile.FileStamp?) {
        (self.patch, self.stamp) = (patch, stamp)
        reloads += 1
        if let overlay = files?.overlay, apply(overlay) { isReady = false }
    }

    func setHtmlLoadState(_: UUID, state: HtmlLoadState, error: String?) {
        // a reload keeps what is on screen until its answer comes
        if state == .loading { return }
        (self.state, self.error) = (state, error)
        isReady = true
        files?.loaded(self, error)
        endWaits()
    }

    func setHtmlPage(_: UUID, _: HtmlPageInfo?) {}
    func pageShown(_ id: UUID) -> Bool { live?.pageShown(id) == true }
    func closePageOnRequest(_ id: UUID) -> Bool { live?.closePageOnRequest(id) == true }
    func setTextSearch(_ id: UUID, query: String) -> Int? { live?.setTextSearch(id, query: query) }
    func setTextSearchReport(_ id: UUID, revision: Int, query: String, matches: Int, current: Int) {
        live?.setTextSearchReport(id, revision: revision, query: query, matches: matches, current: current)
    }
    func setTextChangesReport(_ id: UUID, changes: TextChanges?) { live?.setTextChangesReport(id, changes: changes) }
    func setTextFilesReport(_ id: UUID, files: TextFiles?) { live?.setTextFilesReport(id, files: files) }
    func setTextWrap(_ id: UUID, wrapped: Bool) { live?.setTextWrap(id, wrapped: wrapped) }
    func setTextExpand(_ id: UUID, expanded: Bool) { live?.setTextExpand(id, expanded: expanded) }
    func setTextLogFollowing(_ id: UUID, following: Bool) { live?.setTextLogFollowing(id, following: following) }
    func setTextLogReport(_ id: UUID, _ report: TextLogReport) { live?.setTextLogReport(id, report) }
}
