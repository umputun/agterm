import AppKit
import SwiftUI
import agtermCore

/// FilesPage shows a folder as a tree with the picked file beside it. The file is a page of its own, the one any text
/// file, picture or PDF opens in, built here and never in the registry; it reports through `FilePreview` and answers
/// under this page's id.
@MainActor
final class FilesPage: OverlayPage {
    let id: UUID
    let backgroundColor: String?
    let usesSavedStore = false
    private(set) var overlay: HtmlOverlay
    let model: FilesModel
    let filesView: FilesView
    private static let nothingPicked = "Pick a file"
    /// root is the folder shown now, another worktree's after a switch.
    private(set) var root: String
    /// replica is the way to the machine the folder is on, nil for this Mac's own.
    let replica: HtmlReplicaLink?
    let ask: @MainActor (FolderRequest) async -> FolderAnswer
    /// review is the folder review the page shows, nil on any other page and until its first read.
    var review: FolderReview?
    /// wanted is a card or a note to show once its file does.
    var wanted: Wanted?
    /// jumps counts the ways to a wanted file still under way, which read the folder before `opening` is set.
    var jumps = 0
    /// opened is what the root is, nil until its owner said.
    private var opened: FolderAnswer.Opened?
    /// started is set once the page has the place it opens at; until then it reports none.
    private var started = false
    /// openedFolder is shown open in the tree when the page opens, and selected when nothing else is.
    private var openedFolder: String?
    /// left is the file shown when the page left another screen, with the state its text had there.
    private var left: (path: String, showsChanges: Bool, text: PresentationTextState?)?
    private(set) weak var store: AppStore?
    private var theme: HtmlOverlayTheme
    private var appliedRevision: Int
    private(set) var closed = false
    private(set) var onScreen = true
    private(set) var dropsEnabled = true
    /// listing counts the reads of the folder, so an older answer is dropped.
    private var listing = 0
    private var listed = false
    /// isRead is true once the tree is the folder's, not a review's copies alone.
    private var isRead = false
    /// version is the owner's number of the listing shown, which a refresh names; next is that refresh.
    private var version: Int?
    private var next: Task<Void, Never>?
    /// picks counts what was asked of the tree, so a slower answer to an earlier one is dropped.
    private var picks = 0
    /// reading is the newest listing under way or done.
    private var reading: Task<Void, Never>?
    /// opening is what is on its way to the screen, ended when something else is wanted there.
    private var opening: (showing: Showing, task: Task<Void, Never>)?
    private(set) var preview: FilePreview? { didSet { if oldValue !== preview { oldValue?.release() } } }
    /// parked is the picked file's own page while its changes stand in its place, kept for its scroll position, folds and Find.
    private var parked: FilePreview?
    /// shownFile is the shown file's path on the folder's machine.
    private var shownFile: String?
    /// stamp is the shown file's version, taken before it is read.
    var stamp: BoundedFile.FileStamp?
    /// showing is what the shown file was read for, nil when it has to be read again.
    var showing: Showing?
    /// heading is where a followed link leads in the file at `path`, once that shows.
    private var heading: (path: String, slug: String)?
    /// entersText sends the keys to the file once it shows.
    private var entersText = false
    private var textHadKeys = false

    init(overlay: HtmlOverlay, root: String, store: AppStore, backgroundColor: String?, theme: HtmlOverlayTheme, replica: HtmlReplicaLink?) {
        id = overlay.id
        self.overlay = overlay
        self.store = store
        self.backgroundColor = backgroundColor
        self.theme = theme
        appliedRevision = overlay.reloadRevision
        self.root = root
        self.replica = replica
        ask = Self.owner(of: overlay, replica: replica)
        model = FilesModel(theme: NativeTextTheme(theme, zoom: 1))
        filesView = FilesView(model: model)
        model.page = self
        model.message = Self.nothingPicked
        wire(to: store)
        locate(overlay.folderState?.root)
    }

    // a page shown for another machine never reads this one's disk, whatever became of its link
    private static func owner(of page: HtmlOverlay, replica: HtmlReplicaLink?) -> @MainActor (FolderRequest) async -> FolderAnswer {
        guard page.replicaOf == nil else {
            return { request in
                do {
                    guard let replica else { return .failed(OverlayHtmlError.remoteFile) }
                    return try await replica.folder(request)
                } catch PageServeClient.Failure.refused(let reason) {
                    return .failed(reason)
                } catch {
                    return .failed(OverlayHtmlError.folderUnread)
                }
            }
        }
        guard let owner = FolderOwner(page.source) else { return { _ in .failed(ReviewPageBridge.unreadable) } }
        return { request in
            let answer = await apart { owner.answer(request) }
            guard case .opened(var opened) = answer else { return answer }
            if let place = opened.place { opened.start = FolderStart(page, at: place, places: .shared) }
            return .opened(opened)
        }
    }

    var view: NSView { filesView }
    /// focusView is the side that had the keys last, so a page shown again goes on where the user was.
    var focusView: NSView {
        if let review, review.model.editor != nil, let editor = reviewText?.review?.editorBox?.focusTarget { return editor }
        return textHadKeys ? shown?.focusView ?? filesView : filesView
    }
    var nativeText: NativeTextPage? { model.text }
    var textSteps: (any TextPageSteps)? { shown?.textSteps }
    var reviewed: (any ReviewedPage)? { overlay.source.reviewID == nil ? nil : FolderReviewedPage(page: self) }

    /// shown is the file's page once it has something to show.
    var shown: (any OverlayPage)? { preview.flatMap { $0.state == .loaded ? $0.page : nil } }

    private func wire(to store: AppStore) {
        let id = id
        filesView.setAccessibilityIdentifier("htmlOverlay.page")
        filesView.onKey = { [weak self] in self?.key($0) ?? false }
        filesView.onCancel = { [weak self] in self?.cancel() }
        filesView.onFocus = { [weak store] in
            guard let slot = store?.htmlOverlaySlot(id), let pane = slot.pane else { return }
            slot.session.splitFocused = pane == .right
        }
        filesView.onUserInput = { [weak store] in store?.noteUserActivity() }
        filesView.onSubmit = { [weak self] in self?.reviewText?.review?.submitKey($0) == true }
        filesView.pageHidden = { [weak store] in store?.htmlOverlay(withID: id)?.loadState == .failed }
    }

    func apply(_ overlay: HtmlOverlay) {
        self.overlay = overlay
        preview?.apply(overlay)
        model.cards?.setZoom(HtmlOverlayRegistry.shared.zoom(of: overlay))
        guard overlay.reloadRevision != appliedRevision else { return }
        appliedRevision = overlay.reloadRevision
        locate(started ? root : overlay.folderState?.root)
    }

    // MARK: - the folder

    // the first report waits a turn: the page is built while SwiftUI evaluates the strip that shows it
    private func locate(_ wanted: String?) {
        listing += 1
        next?.cancel()
        let listing = listing
        reading = Task { [weak self, ask] in
            guard await self?.loadReview() != false else { return }
            let answer = await ask(.open(root: wanted))
            guard let self, listing == self.listing, !closed else { return }
            guard case .opened(let opened) = answer else {
                // the worktree shown last can be gone
                if !started, wanted != nil { return locate(nil) }
                return failed(answer, after: .zero)
            }
            if !started { start(opened) }
            self.opened = opened
            model.worktrees = opened.worktrees
            if model.branch == nil { model.branch = opened.worktrees.first { $0.path == root }?.branch }
            list()
        }
    }

    private func start(_ opened: FolderAnswer.Opened) {
        started = true
        root = opened.root
        let start = opened.start
        guard let state = start.state else {
            openedFolder = start.folder
            var place = start.place
            // a review nobody has answered yet opens on the first of its cards
            if let review, review.model.draft.revision == 0, let card = review.source.review.firstCard, let path = card.anchor.path {
                place.selected = path
                wanted = Wanted(path: path, item: .card(card.id), takesKeys: false)
            }
            model.tree.restore(place, folder: start.folder)
            model.showsIgnored = start.place.ignored
            return
        }
        var place = FilePlaces.Place()
        (place.open, place.selected) = (state.open, state.selected)
        model.tree.restore(place, narrowed: state.narrowed)
        (model.showsIgnored, model.showsDiff) = (state.ignored, state.diff)
        left = state.shown.map { ($0, state.showsChanges, start.text) }
    }

    func list() {
        guard opened != nil else { return }
        listing += 1
        next?.cancel()
        let listing = listing, version = version, shown = model.shownPath
        let open = replica == nil ? model.tree.open : state().listed
        let isCut = open.count < model.tree.open.count
        let scope = FileTreeListing.Scope(open: open, whole: !model.tree.filter.isEmpty, ignored: model.showsIgnored)
        reading = Task { [weak self, ask, root] in
            let began = ContinuousClock.now
            let answer = await ask(.list(root: root, scope: scope, known: version, shown: shown))
            guard case .listed(let newest, let found, let stamp) = answer, answer.unread(listed: self?.isRead == true) == nil else {
                guard let self, listing == self.listing, !closed else { return }
                return failed(answer, after: ContinuousClock.now - began)
            }
            let nodes = await Self.apart { found.map(FileTree.Nodes.init) }
            guard let self, listing == self.listing, !closed else { return }
            refresh(after: ContinuousClock.now - began)
            // the text a note is being written on stays, and so does its row
            if review?.versions.isHeld == true { return }
            let changed = shown == model.shownPath && !showsCopy && stamp != self.stamp
            if changed {
                self.stamp = stamp
                // a read of it under way may have begun before the change
                let isRead = opening?.showing.path == model.shownPath
                if isRead { endOpening() }
                // without a stamp the path may be a link out of the folder now, which only the owner checks
                if !model.showsDiff, !isRead, review == nil, stamp != nil, let preview { preview.reload(at: stamp) } else { showing = nil }
            }
            if let found, let nodes {
                (self.version, isRead) = (newest, newest > 0)
                take(found, nodes)
                if isCut, !model.isGit || model.showsIgnored { model.note = "too many open folders, some are shown empty" }
            } else if store?.htmlOverlay(withID: id)?.loadState == .loaded, !changed || showing != nil {
                return
            }
            store?.setHtmlLoadState(id, state: .loaded, error: nil)
            // the filter was typed while only the open folders were being read
            if !model.isGit, !scope.whole, !model.tree.filter.isEmpty { list() } else { settle() }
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

    private func take(_ found: FileTreeListing, _ nodes: FileTree.Nodes) {
        model.branch = found.branch
        model.base = found.base
        model.note = found.note
        model.isGit = found.isGit
        let wanted = model.tree.selected
        model.tree.take(nodes)
        guard !listed else { return }
        listed = true
        if let openedFolder, model.tree.selected != wanted { model.tree.select(openedFolder) }
        model.scrollRequest += 1
        // the first card's file can be one git ignores, which only a jump lists
        if let card = self.wanted, model.tree.entry(card.path) == nil { show(card) }
    }

    private func failed(_ answer: FolderAnswer, after spent: Duration) {
        let message = answer.unread(listed: isRead) ?? OverlayHtmlError.folderUnread
        guard listed else { return store?.setHtmlLoadState(id, state: .failed, error: message) ?? () }
        refresh(after: spent)
        // the next listing that works replaces the line
        version = nil
        model.note = "\(message); the list is old"
        store?.setHtmlLoadState(id, state: .loaded, error: nil)
        reportShown()
    }

    // a slow repository is asked less often, and a page nobody can see not at all
    private func refresh(after spent: Duration) {
        next?.cancel()
        guard onScreen, !closed else { return }
        next = Task { [weak self] in
            repeat {
                try? await Task.sleep(for: max(.seconds(2), spent * 10))
                guard !Task.isCancelled, self != nil else { return }
            } while self?.filesView.window?.occlusionState.contains(.visible) != true
            self?.list()
        }
    }

    // MARK: - where the page was left

    // only what the user did is kept: never a row a refresh moved to, or one found while typing in the filter
    private func remember(_ change: FilePlaces.Change) {
        if replica != nil { return store?.folderChanged(id, change) ?? () }
        guard let place = opened?.place else { return }
        FilePlaces.shared?.take(change, at: place)
    }

    private func rememberSelected() {
        guard let selected = model.tree.selected else { return }
        remember(.init(selected: selected))
    }

    /// show moves the page to another worktree of the repository, at the same place in it.
    func show(_ worktree: FileTreeListing.Worktree) {
        guard worktree.path != root else { return }
        picks += 1
        var place = FilePlaces.Place()
        (place.open, place.selected) = (model.tree.open, model.tree.selected)
        clearFile()
        root = worktree.path
        (opened, version, listed, openedFolder, left) = (nil, nil, false, nil, nil)
        model.tree = FileTree()
        model.tree.restore(place)
        model.branch = worktree.branch
        (model.base, model.note, model.refusal) = (nil, nil, nil)
        model.isGit = true
        store?.setHtmlLoadState(id, state: .loading, error: nil)
        reportShown()
        locate(root)
    }

    func toggleIgnored() {
        guard model.isGit else { return }
        picks += 1
        model.showsIgnored.toggle()
        let shows = model.showsIgnored
        remember(.init(ignored: shows))
        reportTree()
        list()
    }

    /// narrow takes an empty `folder` for the whole tree.
    func narrow(to folder: String) { setOpen(remembered: false) { $0.narrow(to: folder) } }

    /// go moves the tree to `path` and shows it, or says why it cannot; `byUser` is a link followed, which is remembered.
    /// The tree stays as it is until the path is found, or once the user has picked something else.
    func go(to path: String, heading slug: String? = nil, byUser: Bool = false) async -> String? {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        picks += 1
        let pick = picks
        if !listed { await finishReading() }
        guard pick == picks, opened != nil else { return OverlayHtmlError.folderMoved }
        if path != model.shownPath, let review {
            guard review.leave(), await review.versions.settle() else { return TextChangesFailure.unsaved.message }
        }
        guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        let answer = await ask(.find(root: root, path: path))
        guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        if case .failed(let message) = answer { return message }
        guard case .found(let entry) = answer, let found = entry else { return OverlayHtmlError.notInFolder(path) }
        model.tree.setFilter("")
        model.tree.openParents(of: path)
        let showsMore = model.isGit && found.isIgnored && !model.showsIgnored
        if showsMore { model.showsIgnored = true }
        if model.tree.entry(path)?.kind != found.kind {
            list()
            await finishReading()
            guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        }
        guard model.tree.entry(path) != nil else { return OverlayHtmlError.notInFolder(path) }
        model.tree.reveal(path)
        model.scrollRequest += 1
        heading = slug.map { (path, $0) }
        if byUser {
            rememberSelected()
            if showsMore { remember(.init(ignored: true)) }
        }
        openSelected()
        showHeading()
        // a caller's next command is for this file
        await finishOpening()
        return pick == picks && !closed && (found.kind == .folder || model.shownPath == path) ? nil : OverlayHtmlError.folderMoved
    }

    private func followed(_ file: String, _ slug: String?) {
        guard let path = FileTree.relative(file, to: root) else {
            picks += 1
            model.refusal = "outside the folder: \(replica == nil ? (file as NSString).abbreviatingWithTildeInPath : file)"
            return
        }
        Task { [weak self] in
            let refusal = await self?.go(to: path, heading: slug, byUser: true)
            if refusal != OverlayHtmlError.folderMoved { self?.model.refusal = refusal }
        }
    }

    private func showHeading() {
        guard let heading, heading.path == model.shownPath, preview?.state == .loaded, let text = model.text else { return }
        self.heading = nil
        text.follow(.fragment(heading.slug))
    }

    // MARK: - the shown row

    // a refresh keeps what is on its way or shown unless it would be read differently now
    private func settle() {
        if let left, model.tree.lacks(left.path) { self.left = nil }
        guard let path = target else {
            endOpening()
            return reportTree()
        }
        if path != model.shownPath, path != opening?.showing.path {
            return openSelected(after: model.tree.filter.isEmpty ? nil : .milliseconds(150), byUser: false)
        }
        if path == model.shownPath, model.tree.lacks(path) || model.tree.entry(path)?.kind == .folder { clearFile() } else { openTarget() }
        reportShown()
    }

    /// target is the file to be beside the tree: the selected one, and beside a selected folder the last one shown.
    var target: String? {
        guard let row = model.tree.selectedRow, row.kind != .folder else { return model.shownPath ?? left?.path }
        return row.path
    }

    private func endOpening() {
        opening?.task.cancel()
        opening = nil
    }

    private func clearFile() {
        endOpening()
        retire()
        closeParked()
        review?.versions.fileGone()
        model.isCopy = false
        defer { showCards(of: nil, nil) }
        (model.shownPath, shownFile, stamp, showing, model.changeNote) = (nil, nil, nil, nil, nil)
        model.message = Self.nothingPicked
        if let overlay = store?.pickFile(id, nil) { self.overlay = overlay }
    }

    // a reload forgets the page's current file, which Copy Link and the read-back name
    private func reportShown() {
        store?.setHtmlPage(id, shownFile.map { HtmlPageInfo(page: $0, title: nil, canGoBack: false, canGoForward: false) })
        reportTree()
    }

    private func reportTree() {
        if started { store?.setFolderState(id, state()) }
    }

    private func state() -> FolderState {
        var state = FolderState(root: root)
        let row = model.tree.selected.flatMap(model.tree.entry)
        (state.open, state.selected, state.kind) = (model.tree.open, model.tree.selected, row?.kind)
        state.narrowed = model.tree.base.isEmpty ? nil : model.tree.base
        (state.ignored, state.diff) = (model.isGit && model.showsIgnored, model.isGit && model.showsDiff)
        (state.shown, state.showsChanges) = (model.shownPath ?? left?.path, model.shownPath == nil ? left?.showsChanges == true : overlay.showsChanges)
        state.base = model.base.flatMap { $0.main ?? $0.commit.map { _ in "HEAD" } }
        state.error = shownFile == nil ? nil : model.message
        return state
    }

    // git and the disk block their thread, which the cooperative pool has few of
    private nonisolated static func apart<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) }
        }
    }

    func filter(_ text: String) {
        let text = NativeTextPage.capped(text), began = model.tree.filter.isEmpty
        guard text != model.tree.filter else { return }
        picks += 1
        model.tree.setFilter(text)
        if !model.isGit, began || text.isEmpty { list() }
        if !text.isEmpty { openSelected(after: .milliseconds(150)) }
    }

    /// move steps the selection and opens the file it reaches, a held key only the one it stops at.
    func move(by step: Int, repeated: Bool) {
        picks += 1
        model.tree.move(by: step)
        rememberSelected()
        openSelected(after: repeated ? .milliseconds(100) : nil)
    }

    func clicked(_ row: FileTree.Row) {
        filesView.onUserInput?()
        store?.pageTaken(id)
        focusTree()
        picks += 1
        model.tree.select(row.path)
        if row.kind == .folder { return setOpen { $0.setOpen(row.path, !row.isOpen) } }
        rememberSelected()
        openSelected()
    }

    private func setOpen(remembered: Bool = true, _ change: (inout FileTree) -> Void) {
        picks += 1
        let before = model.tree.open
        change(&model.tree)
        let after = model.tree.open
        if remembered {
            rememberSelected()
            remember(.init(opened: after.subtracting(before), closed: before.subtracting(after)))
        }
        // outside git, and in an ignored folder, a folder is read once it opens
        if !model.isGit || model.showsIgnored, !after.isSubset(of: before) { list() }
        openSelected()
    }

    // MARK: - the file

    private func openSelected(after delay: Duration? = nil, byUser: Bool = true) {
        model.refusal = nil
        if byUser, wanted?.path != model.tree.selected { wanted = nil }
        if heading?.path != model.tree.selected { heading = nil }
        reportTree()
        if model.tree.selected != model.shownPath { entersText = false }
        // text the draft refused stays on screen, and the file picked comes once the editor is closed
        if byUser, target != model.shownPath { _ = review?.leave() }
        openTarget(after: delay)
    }

    /// Showing is all that decides what stands beside the tree but the file's own content.
    struct Showing: Equatable {
        let path: String
        let entry: FileTreeListing.Entry?
        /// base is what the file's changes are compared with, nil when the file itself shows.
        let base: FileTreeListing.Base?
        let showsDiff: Bool
        /// isNoted is true for a file with a card or a note, whose copy shows.
        let isNoted: Bool
    }

    /// Found is what there is to show of a file.
    struct Found {
        /// file is its path on the folder's machine, nil for one outside the folder.
        var file: String?
        var changes: FileChanges?
        /// copied is the version a folder review shows.
        var copied: FolderAnswer.Copied?
        /// problem says why there is nothing to show.
        var problem: String?
    }

    func openTarget(after delay: Duration? = nil) {
        if review?.versions.isHeld == true { return }
        let wanted = target.map {
            let showsDiff = model.isGit && model.showsDiff
            return Showing(path: $0, entry: model.tree.entry($0), base: showsDiff ? model.base : nil, showsDiff: showsDiff,
                           isNoted: review?.noted.contains($0) == true)
        }
        guard opening == nil || opening?.showing != wanted else { return }
        endOpening()
        guard let wanted, wanted != showing else { return }
        let task = Task { [weak self, ask, root] in
            if let delay { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let file = FolderRequest.file(root: root, path: wanted.path, showsDiff: wanted.showsDiff)
            var answer = await ask(wanted.showsDiff ? file : self?.copyRequest(wanted) ?? file), compared: FolderAnswer.File?
            var isOld = false
            if wanted.showsDiff, !Task.isCancelled, case .file(let found) = answer {
                // changes made from a newer listing would stand under the older one's marks and base
                isOld = found.entry != wanted.entry || found.base != wanted.base
                if !isOld, found.changes?.diff == nil, let copy = self?.copyRequest(wanted) { (compared, answer) = (found, await ask(copy)) }
            }
            guard let self, !Task.isCancelled, !closed else { return }
            opening = nil
            if review?.versions.isHeld == true || showCopy(answer, wanted, compared) { return }
            guard case .file(let file) = answer else { return failed(answer, after: .zero) }
            if isOld {
                version = nil
                list()
                return await finishReading()
            }
            stamp = file.stamp
            showing = wanted
            show(wanted.path, Found(file: file.path, changes: file.changes))
        }
        opening = (wanted, task)
    }

    var isOpening: Bool { jumps > 0 || opening != nil || preview?.isReady == false }

    // a refresh may put another reading in the place of the one waited for, and the next command is for the text itself
    private func finishOpening() async {
        while !closed {
            if let task = opening?.task { await task.value } else if await preview?.ready() != true { return }
        }
    }

    /// setDiff shows what changed in the picked file and in each one picked after it, or the files again.
    func setDiff(_ on: Bool) {
        guard model.isGit, on != model.showsDiff, !model.isWriting else { return }
        picks += 1
        model.showsDiff = on
        reportTree()
        openTarget()
    }

    /// diff is `setDiff` for a command, answered once the file shows, with the reason when it does not.
    func diff(_ mode: ControlToggleMode) async -> Result<Bool, FolderPageFailure> {
        if !listed { await finishReading() }
        guard !closed else { return .failure(.init(message: OverlayHtmlError.folderMoved)) }
        guard model.isGit else { return .failure(.init(message: OverlayHtmlError.folderWithoutGit)) }
        let on = mode.desiredValue(current: model.showsDiff), before = (picks, target)
        if on != model.showsDiff, let review {
            guard !model.isWriting else { return .failure(.init(message: "a note is being written, save or cancel it first")) }
            guard await review.versions.settle() else { return .failure(.init(message: TextChangesFailure.unsaved.message)) }
        }
        guard before == (picks, target), !closed else { return .failure(.init(message: OverlayHtmlError.folderMoved)) }
        setDiff(on)
        // a refresh can move the selection too, when the file goes
        let shown = (picks, target)
        await finishOpening()
        return closed || shown != (picks, target) || model.showsDiff != on ? .failure(.init(message: OverlayHtmlError.folderMoved)) : .success(on)
    }

    func refusal(_ path: String) -> String? { model.tree.entry(path)?.refusal }

    func show(_ path: String, _ found: Found) {
        let isSame = path == model.shownPath, diff = found.changes?.diff, file = found.file, copied = found.copied
        model.changeNote = found.changes?.note
        model.isCopy = copied?.isCopy == true
        shownFile = file ?? root + "/" + path
        let refusal = diff != nil ? nil : found.problem
            ?? (copied == nil ? refusal(path) ?? (file == nil ? "Outside the folder, not shown" : nil) : nil)
        let source: HtmlSource? = if diff != nil { .text(path: shownFile ?? path, line: nil) } else {
            refusal == nil ? file.map { Self.source($0, copied) } : nil
        }
        let shownSource = replica == nil ? source : source?.replicated
        let place = review.map { FolderReviewPlace($0, path: path, part: diff == nil ? .text : .changes, copied: copied) }
        if isSame, refusal == nil, let preview, let page = preview.page, page.overlay.showsChanges == (diff != nil),
           copied == nil || page.overlay.source == shownSource {
            page.nativeText?.changes = diff
            if let copied { reshow(copied) } else if diff != nil || preview.stamp != stamp { preview.reload(at: stamp) }
            return reportShown()
        }
        // the file and its changes trade places, the keys staying where the user had them
        let takesKeys = isSame && (preview?.page?.holdsFocus == true || model.cards?.holdsFocus == true)
        let isParked = copied == nil || parked?.page?.overlay.source == shownSource, back = isSame && refusal == nil && diff == nil && isParked ? parked : nil
        if isSame, diff != nil, preview?.state == .loaded {
            detach()
            parked = preview
            review?.versions.parked = preview?.page?.nativeText?.review?.place?.read?.file.version
            parked?.page?.setOnScreen(false)
            preview = nil
        } else {
            retire()
            if back == nil { closeParked() }
        }
        if copied == nil { review?.versions.fileGone() }
        model.shownPath = path
        defer { showCards(of: path, copied) }
        guard let store, var overlay = store.pickFile(id, shownSource, changes: diff != nil) else { return }
        if let left, left.path == path, left.showsChanges == (diff != nil), let text = left.text, let seeded = store.seedText(id, text) { overlay = seeded }
        left = nil
        self.overlay = overlay
        guard refusal == nil, let picked = overlay.pickedPage(state: .loading, error: nil) else {
            model.message = refusal
            entersText = false
            return reportShown()
        }
        reportShown()
        if takesKeys { entersText = true }
        if let back { return unpark(back, zoom: HtmlOverlayRegistry.shared.zoom(of: overlay), copied) }
        let preview = FilePreview(files: self, store: store, stamp: stamp)
        self.preview = preview
        let page = HtmlOverlayRegistry.shared.pickedPage(for: picked, sink: preview, store: store, files: self, place: place)
        preview.page = page
        // the page reads a turn later
        page.nativeText?.changes = diff
        wire(page)
        attach(page)
    }

    private func attach(_ page: any OverlayPage) {
        page.setOnScreen(onScreen)
        page.setDropsEnabled(dropsEnabled)
        model.text = page.nativeText
        page.nativeText?.bar.folder = model
        page.nativeText?.bar.toolTipsShown = model.toolTipsShown
        setPointer(toolTips: model.toolTipsShown, taken: model.takesPointer)
        filesView.setFile(page.view)
    }

    private func detach() {
        if preview?.page?.holdsFocus == true { focusTree() }
        model.text = nil
        model.message = nil
        filesView.setFile(nil)
    }

    private func unpark(_ back: FilePreview, zoom: Double, _ copied: FolderAnswer.Copied?) {
        parked = nil
        review?.versions.parked = nil
        preview = back
        guard let page = back.page else { return }
        page.applyTheme(theme)
        page.setZoom(zoom)
        attach(page)
        page.nativeText?.resume()
        if let overlay = store?.htmlOverlay(withID: id) { self.overlay = overlay }
        fileLoaded(back, error: nil)
        if let copied { reshow(copied) } else if back.stamp != stamp { back.reload(at: stamp) }
    }

    private func closeParked() {
        parked?.page?.close()
        parked = nil
        review?.versions.parked = nil
    }

    // Tab leads back to the tree, and Esc closes an open filter before the page
    func wire(_ page: any OverlayPage) {
        if let text = page.nativeText {
            text.onFile = { [weak self] in self?.followed($0, $1) }
            let key = text.textView.body.onKey
            text.textView.body.onKey = { [weak self] event in
                self?.pageKey(event) == true || key?(event) == true
            }
            text.textView.body.onCancel = { [weak self, weak text] in
                guard let text, !GhosttySurfaceView.paletteOwnsFocus(in: text.textView.window), !text.stepBack() else { return }
                self?.cancel()
            }
        } else if let web = page as? HtmlOverlayPage {
            web.webView.onKey = { [weak self] in self?.pageKey($0) == true || self?.reviewKey($0) == true }
            web.webView.onCancel = { [weak self, weak web] in
                guard let web, web.webView.window?.firstResponder === web.webView else { return }
                self?.cancel()
            }
        }
    }

    // the keys the tree and the file share
    private func pageKey(_ event: NSEvent) -> Bool {
        if FilesView.switches(event) { focusTree(); return true }
        disarm(event)
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]), Self.letter(of: event) == "d", model.isGit else { return false }
        if !event.isARepeat { setDiff(!model.showsDiff) }
        return true
    }

    private static func letter(of event: NSEvent) -> String? {
        chordKey(forKeyCode: event.keyCode, produced: event.charactersIgnoringModifiers, layoutIsASCIICapable: KeyboardLayout.isASCIICapable)
    }

    /// holds is true for the page beside the tree, the only one that may speak for the folder's.
    func holds(_ preview: FilePreview) -> Bool { preview === self.preview }

    /// fileLoaded hears the file's page get something to show, or fail.
    func fileLoaded(_ preview: FilePreview, error: String?) {
        guard holds(preview), let page = preview.page else { return }
        let isFirst = !filesView.showsFile
        preview.apply(overlay)
        if preview.state == .failed {
            if page.holdsFocus { focusTree() }
            entersText = false
            // the strip names the file already
            model.message = (error ?? "The file could not be read").replacingOccurrences(of: ": \(overlay.current?.page ?? "")", with: "")
        } else {
            model.message = nil
        }
        filesView.showsFile = preview.state == .loaded
        reportTree()
        showHeading()
        if isFirst, preview.state == .loaded, page.overlay.showsChanges { page.nativeText?.moveChange(forward: true) }
        if entersText, model.focused { focusText() }
    }

    private func retire() {
        guard let page = preview?.page else { return }
        detach()
        preview = nil
        page.close()
    }

    // MARK: - keys and focus

    private func key(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        if FilesView.switches(event) { focusText(); return true }
        disarm(event)
        let repeated = event.isARepeat
        switch event.keyCode {
        case 125: move(by: 1, repeated: repeated)
        case 126: move(by: -1, repeated: repeated)
        case 123: setOpen { $0.stepOut() }
        case 124: setOpen { $0.stepIn() }
        case 36, 76: focusText()
        default:
            // typed with Shift on some layouts
            if event.characters == "/" { focusFilter(); return true }
            if event.characters == "." { toggleIgnored(); return true }
            guard !event.modifierFlags.contains(.shift) else { return reviewKey(event) }
            switch Self.letter(of: event) {
            case "j": move(by: 1, repeated: repeated)
            case "k": move(by: -1, repeated: repeated)
            case "h": setOpen { $0.stepOut() }
            case "l": setOpen { $0.stepIn() }
            case "/": focusFilter()
            case "d" where model.isGit: if !repeated { setDiff(!model.showsDiff) }
            default: return reviewKey(event)
            }
        }
        return true
    }

    // one layer a press: the filter first, then the page
    private func cancel() {
        guard !GhosttySurfaceView.paletteOwnsFocus(in: filesView.window) else { return }
        guard model.tree.filter.isEmpty || filesView.pageHidden?() == true else { return closeFilter() }
        if overlay.source.reviewID == nil { store?.escapeHtmlOverlay(id) } else { cancelReview() }
    }

    func focusTree() { filesView.window?.makeFirstResponder(filesView) }

    /// focusText gives the keys to the shown file, or to the selected one as soon as it shows.
    func focusText() {
        rememberSelected()
        if let row = model.tree.selectedRow, row.kind != .folder, row.path != model.shownPath {
            openTarget()
            entersText = true
            return
        }
        entersText = preview?.state == .loading
        guard let page = shown ?? (model.cards?.review?.order.isEmpty == false ? model.cards : nil) else { return }
        filesView.window?.makeFirstResponder(page.focusView)
    }

    /// treeTook notes that the tree or its filter took the keys, or lost them, which drops a move into the text that waits
    /// for its file.
    func treeTook(keys: Bool) {
        if keys { return textHadKeys = false }
        entersText = false
        // who took them is known only after the switch
        DispatchQueue.main.async { [weak self] in
            if self?.shown?.holdsFocus == true { self?.textHadKeys = true }
        }
    }

    private func focusFilter() { model.filterRequest += 1 }

    /// closeFilter shows the whole tree again and gives it the keys.
    func closeFilter() {
        let held = model.focused
        filter("")
        rememberSelected()
        if held { focusTree() }
    }

    func filterFocused(_ focused: Bool) {
        filesView.filterFocused = focused
        guard focused else { return }
        filesView.onFocus?()
        store?.pageTaken(id)
    }

    func focusSearch() {
        if searchesTree { focusFilter() } else { model.text?.focusSearch() }
    }

    // a picture or a PDF with the keys has no Find, and the filter is not what the user is looking at
    private var searchesTree: Bool { model.focused || model.text == nil && shown?.holdsFocus != true }

    func toggleSearch() {
        if filesView.filterFocused { return closeFilter() }
        if searchesTree { focusFilter() } else { model.text?.toggleSearch() }
    }

    func fieldReturn() -> PageFieldReturn? {
        guard filesView.filterFocused else { return shown?.fieldReturn() }
        return PageFieldReturn(page: id) { [weak self] in self?.focusFilter() }
    }

    // MARK: - what every page answers

    func setPointer(toolTips: Bool, taken: Bool) {
        if model.toolTipsShown != toolTips { model.toolTipsShown = toolTips }
        if model.takesPointer != taken { model.takesPointer = taken }
        model.text?.textView.takesPointer = taken
        model.cards?.textView.takesPointer = taken
        (preview?.page?.view as? HtmlOverlayWebView)?.toolTipsShown = toolTips
        (preview?.page?.view as? HtmlOverlayWebView)?.takesPointer = taken
    }

    func setOnScreen(_ onScreen: Bool) {
        let was = self.onScreen
        self.onScreen = onScreen
        preview?.page?.setOnScreen(onScreen)
        model.cards?.setOnScreen(onScreen)
        if !onScreen { next?.cancel() } else if !was, listed { list() }
    }

    func setDropsEnabled(_ enabled: Bool) {
        dropsEnabled = enabled
        filesView.setDropsEnabled(enabled)
        preview?.page?.setDropsEnabled(enabled)
        model.cards?.setDropsEnabled(enabled)
    }

    func applyTheme(_ theme: HtmlOverlayTheme) {
        self.theme = theme
        model.theme = NativeTextTheme(theme, zoom: 1)
        filesView.paint()
        preview?.page?.applyTheme(theme)
        model.cards?.applyTheme(theme)
    }

    func setZoom(_ zoom: Double) { preview?.page?.setZoom(zoom) }

    func navigate(_ navigation: HtmlNavigation) -> String? {
        shown?.navigate(navigation) ?? (shown == nil ? OverlayHtmlError.notRealized : nil)
    }

    func copyLink() {
        HtmlOverlayRegistry.shared.sharing.copy(URL(fileURLWithPath: overlay.current?.page ?? root).absoluteString)
    }

    func retryClose(in _: any HtmlPageSink) {}

    func close() {
        guard !closed else { return }
        closed = true
        next?.cancel()
        FilePlaces.shared?.save()
        endOpening()
        review?.close()
        retire()
        closeParked()
        closeCards()
        filesView.onKey = nil
        filesView.onSubmit = nil
        filesView.onCancel = nil
        filesView.onFocus = nil
        filesView.onUserInput = nil
    }
}

extension FilesPage: FolderPageSteps {
    func openFile(_ path: String) async -> String? { await go(to: path) }
}

extension FilesPage: PageFields {
    private func isFilter(_ editor: NSTextView) -> Bool {
        editor.isFieldEditor && (editor.delegate as? NSView)?.isDescendant(of: filesView.tree) == true
    }

    func holdsField(_ editor: NSTextView) -> Bool { isFilter(editor) || reviewText?.holdsField(editor) == true }

    func isNoteEditor(_ editor: NSTextView) -> Bool { reviewText?.isNoteEditor(editor) == true }

    func fieldShows(_ text: String, in editor: NSTextView) -> Bool {
        isFilter(editor) ? model.tree.filter == text : reviewText?.fieldShows(text, in: editor) == true
    }
}
