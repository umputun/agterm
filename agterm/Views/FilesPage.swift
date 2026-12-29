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
    private var reader: FileTreeReader
    /// place is what the root is, nil until it was looked up.
    private var place: FileTreeReader.Place?
    /// openedFolder is shown open in the tree when the page opens, and selected when nothing else is.
    private var openedFolder: String?
    private weak var store: AppStore?
    private var theme: HtmlOverlayTheme
    private var appliedRevision: Int
    private var closed = false
    private var onScreen = true
    private var dropsEnabled = true
    /// listing counts the reads of the folder, so an older answer is dropped.
    private var listing = 0
    private var listed = false
    /// last is the listing shown, which a refresh compares with; next is that refresh.
    private var last: FileTreeListing?
    private var next: Task<Void, Never>?
    /// picks counts what was asked of the tree, so a slower answer to an earlier one is dropped.
    private var picks = 0
    /// reading is the newest listing under way or done.
    private var reading: Task<Void, Never>?
    /// opening is what is on its way to the screen, ended when something else is wanted there.
    private var opening: (showing: Showing, task: Task<Void, Never>)?
    private var preview: FilePreview?
    /// parked is the picked file's own page while its changes stand in its place, kept for its scroll position, folds and Find.
    private var parked: FilePreview?
    private var shownFile: String?
    /// stamp is the shown file's version, taken before it is read.
    private var stamp: BoundedFile.FileStamp?
    /// showing is what the shown file was read for, nil when it has to be read again.
    private var showing: Showing?
    /// heading is where a followed link leads in the file at `path`, once that shows.
    private var heading: (path: String, slug: String)?
    /// entersText sends the keys to the file once it shows.
    private var entersText = false

    init(overlay: HtmlOverlay, root: String, store: AppStore, backgroundColor: String?, theme: HtmlOverlayTheme) {
        id = overlay.id
        self.overlay = overlay
        self.store = store
        self.backgroundColor = backgroundColor
        self.theme = theme
        appliedRevision = overlay.reloadRevision
        reader = FileTreeReader(root: root)
        model = FilesModel(theme: NativeTextTheme(theme, zoom: 1))
        filesView = FilesView(model: model)
        model.page = self
        model.message = Self.nothingPicked
        openedFolder = overlay.openedFolder
        wire(to: store)
        locate(restoring: .remembered)
    }

    /// root is the folder shown now, another worktree's after a switch.
    var root: String { reader.root }
    var view: NSView { filesView }
    var focusView: NSView { model.focused ? filesView : shown?.focusView ?? filesView }
    var nativeText: NativeTextPage? { model.text }
    var textSteps: (any TextPageSteps)? { shown?.textSteps }
    var reviewed: (any ReviewedPage)? { nil }

    /// shown is the file's page once it has something to show.
    private var shown: (any OverlayPage)? { preview.flatMap { $0.state == .loaded ? $0.page : nil } }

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
        filesView.pageHidden = { [weak store] in store?.htmlOverlay(withID: id)?.loadState == .failed }
    }

    func apply(_ overlay: HtmlOverlay) {
        self.overlay = overlay
        preview?.apply(overlay)
        guard overlay.reloadRevision != appliedRevision else { return }
        appliedRevision = overlay.reloadRevision
        locate(restoring: listed ? nil : .remembered)
    }

    // MARK: - the folder

    /// Restored is the place the tree opens at: where the user left the repository, or the one shown before a switch.
    private enum Restored {
        case remembered, place(FilePlaces.Place)
    }

    // the first report waits a turn: the page is built while SwiftUI evaluates the strip that shows it
    private func locate(restoring: Restored?) {
        listing += 1
        next?.cancel()
        let listing = listing, reader = reader
        reading = Task { [weak self] in
            let (place, worktrees) = await Self.apart {
                let place = reader.place()
                return (place, (try? place.get())?.hasWorktrees == true ? reader.worktrees() : [])
            }
            guard let self, listing == self.listing, !closed else { return }
            switch place {
            case .failure(let failure): failed(failure, after: .zero)
            case .success(let place):
                self.place = place
                model.worktrees = worktrees
                if model.branch == nil { model.branch = worktrees.first { $0.path == reader.root }?.branch }
                if let restoring {
                    let left = switch restoring {
                    case .remembered: HtmlOverlayRegistry.shared.places?.place(of: place.key).below(place.prefix) ?? .init()
                    case .place(let left): left
                    }
                    model.tree.restore(left, folder: openedFolder)
                    model.showsIgnored = left.ignored
                }
                list()
            }
        }
    }

    private func list() {
        guard let place else { return }
        listing += 1
        next?.cancel()
        let listing = listing, reader = reader, last = last, shown = shownFile
        let scope = FileTreeReader.Scope(open: model.tree.open, whole: !model.tree.filter.isEmpty, ignored: model.showsIgnored)
        reading = Task { [weak self] in
            let began = ContinuousClock.now
            let (result, stamp) = await Self.apart {
                (reader.list(place, scope).map { $0 == last ? nil : ($0, FileTree.Nodes($0)) }, shown.flatMap(BoundedFile.stamp))
            }
            guard let self, listing == self.listing, !closed else { return }
            switch result {
            case .success(let new):
                refresh(after: ContinuousClock.now - began)
                let changed = shown == shownFile && stamp != self.stamp
                if changed {
                    self.stamp = stamp
                    // a read of it under way may have begun before the change
                    let isRead = opening?.showing.path == model.shownPath
                    if isRead { endOpening() }
                    if !model.showsDiff, !isRead, let preview { preview.reload(at: stamp) } else { showing = nil }
                }
                if let new {
                    take(new.0, new.1)
                } else if store?.htmlOverlay(withID: id)?.loadState == .loaded, !changed || showing != nil {
                    return
                }
                store?.setHtmlLoadState(id, state: .loaded, error: nil)
                // the filter was typed while only the open folders were being read
                if !model.isGit, !scope.whole, !model.tree.filter.isEmpty { list() } else { settle() }
            case .failure(let failure): failed(failure, after: ContinuousClock.now - began)
            }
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
        last = found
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
    }

    private func failed(_ failure: FileTreeReader.Failure, after spent: Duration) {
        guard listed else { return store?.setHtmlLoadState(id, state: .failed, error: failure.message) ?? () }
        refresh(after: spent)
        // the next listing that works replaces the line
        last = nil
        model.note = "\(failure.message); the list is old"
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
    private func remember(_ change: (inout FilePlaces.Place, String) -> Void) {
        guard let place else { return }
        HtmlOverlayRegistry.shared.places?.change(place.key) { change(&$0, place.prefix) }
    }

    private func rememberSelected() {
        guard let selected = model.tree.selected else { return }
        remember { $0.selected = $1 + selected }
    }

    /// show moves the page to another worktree of the repository, at the same place in it.
    func show(_ worktree: FileTreeReader.Worktree) {
        guard worktree.path != reader.root else { return }
        picks += 1
        var left = FilePlaces.Place()
        (left.open, left.selected, left.ignored) = (model.tree.open, model.tree.selected, model.showsIgnored)
        clearFile()
        reader = FileTreeReader(root: worktree.path)
        (place, last, listed, openedFolder) = (nil, nil, false, nil)
        model.tree = FileTree()
        model.branch = worktree.branch
        (model.base, model.note, model.refusal) = (nil, nil, nil)
        model.isGit = true
        store?.setHtmlLoadState(id, state: .loading, error: nil)
        reportShown()
        locate(restoring: .place(left))
    }

    func toggleIgnored() {
        guard model.isGit else { return }
        picks += 1
        model.showsIgnored.toggle()
        let shows = model.showsIgnored
        remember { place, _ in place.ignored = shows }
        reportTree()
        list()
    }

    /// narrow takes an empty `folder` for the whole tree.
    func narrow(to folder: String) { setOpen(remembered: false) { $0.narrow(to: folder) } }

    /// go moves the tree to `path` and shows it, or says why it cannot; `byUser` is a link followed, which is remembered.
    /// Nothing changes until the path is found, or once the user has picked something else.
    func go(to path: String, heading slug: String? = nil, byUser: Bool = false) async -> String? {
        let path = path.hasSuffix("/") ? String(path.dropLast()) : path
        picks += 1
        let pick = picks
        if !listed { await finishReading() }
        guard pick == picks, let place else { return OverlayHtmlError.folderMoved }
        let reader = reader, known = model.tree.entry(path)
        let scope = FileTreeReader.Scope(open: model.tree.open.union(FileTree.parents(of: path)), ignored: true)
        let found = await Self.apart {
            reader.locate(path) == nil ? nil : known ?? (try? reader.list(place, scope).get()).flatMap { FileTree.Nodes($0).entry(path) }
        }
        guard pick == picks, !closed else { return OverlayHtmlError.folderMoved }
        guard let found else { return OverlayHtmlError.notInFolder(path) }
        model.tree.setFilter("")
        model.tree.openParents(of: path)
        let showsMore = model.isGit && found.isIgnored && !model.showsIgnored
        if showsMore { model.showsIgnored = true }
        if model.tree.entry(path) == nil {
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
            if showsMore { remember { place, _ in place.ignored = true } }
        }
        openSelected()
        showHeading()
        // a caller's next command is for this file
        await finishOpening()
        return pick == picks && !closed && (found.kind == .folder || model.shownPath == path) ? nil : OverlayHtmlError.folderMoved
    }

    private func followed(_ file: String, _ slug: String?) {
        guard let path = reader.relative(file) else {
            picks += 1
            model.refusal = "outside the folder: \((file as NSString).abbreviatingWithTildeInPath)"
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
        guard let path = target else {
            endOpening()
            return reportTree()
        }
        if path != model.shownPath, path != opening?.showing.path {
            return openSelected(after: model.tree.filter.isEmpty ? nil : .milliseconds(150))
        }
        if path == model.shownPath, model.tree.lacks(path) || model.tree.entry(path)?.kind == .folder { clearFile() } else { openTarget() }
        reportShown()
    }

    /// target is the file to be beside the tree: the selected one, and beside a selected folder the last one shown.
    private var target: String? {
        guard let row = model.tree.selectedRow, row.kind != .folder else { return model.shownPath }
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
        let row = model.tree.selected.flatMap(model.tree.entry), base = model.tree.base
        let kind: String? = switch row?.kind {
        case .file: "file"
        case .folder: "folder"
        case .repository: "repository"
        case nil: nil
        }
        store?.setFileTree(id, ControlFileTreeNode(root: reader.root, path: row?.path, kind: kind, narrowed: base.isEmpty ? nil : base,
                                                   ignored: model.isGit && model.showsIgnored ? true : nil,
                                                   diff: model.isGit && model.showsDiff ? true : nil, base: model.base.flatMap { $0.main ?? $0.commit.map { _ in "HEAD" } },
                                                   error: shownFile == nil ? nil : model.message))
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
            remember { place, prefix in
                place.open.formUnion(after.subtracting(before).map { prefix + $0 })
                place.open.subtract(before.subtracting(after).map { prefix + $0 })
            }
        }
        // outside git, and in an ignored folder, a folder is read once it opens
        if !model.isGit || model.showsIgnored, !after.isSubset(of: before) { list() }
        openSelected()
    }

    // MARK: - the file

    private func openSelected(after delay: Duration? = nil) {
        model.refusal = nil
        if heading?.path != model.tree.selected { heading = nil }
        reportTree()
        if model.tree.selected != model.shownPath { entersText = false }
        openTarget(after: delay)
    }

    /// Showing is all that decides what stands beside the tree but the file's own content.
    private struct Showing: Equatable {
        let path: String
        let entry: FileTreeListing.Entry?
        /// base is what the file's changes are compared with, nil when the file itself shows.
        let base: FileTreeListing.Base?
        let showsDiff: Bool
    }

    private func openTarget(after delay: Duration? = nil) {
        let wanted = target.map {
            let showsDiff = model.isGit && model.showsDiff
            return Showing(path: $0, entry: model.tree.entry($0), base: showsDiff ? model.base : nil, showsDiff: showsDiff)
        }
        guard opening == nil || opening?.showing != wanted else { return }
        endOpening()
        guard let wanted, wanted != showing else { return }
        let reader = reader, entry = wanted.showsDiff && wanted.entry?.kind == .file ? wanted.entry : nil
        let task = Task { [weak self] in
            if let delay { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let (file, stamp, changes) = await Self.apart {
                let file = reader.locate(wanted.path)
                return (file, file.flatMap(BoundedFile.stamp), entry.map { reader.changes(of: $0, since: wanted.base) })
            }
            guard let self, !Task.isCancelled, !closed else { return }
            opening = nil
            self.stamp = stamp
            showing = wanted
            show(wanted.path, file: file, changes: changes)
        }
        opening = (wanted, task)
    }

    // a refresh may put another reading in the place of the one waited for
    private func finishOpening() async {
        while !closed, let task = opening?.task { await task.value }
    }

    /// setDiff shows what changed in the picked file and in each one picked after it, or the files again.
    func setDiff(_ on: Bool) {
        guard model.isGit, on != model.showsDiff else { return }
        picks += 1
        model.showsDiff = on
        reportTree()
        openTarget()
    }

    /// diff is `setDiff` for a command, answered once the file shows, with the reason when it does not.
    func diff(_ mode: ControlToggleMode) async -> Result<Bool, FileTreeReader.Failure> {
        if !listed { await finishReading() }
        guard !closed else { return .failure(.init(message: OverlayHtmlError.folderMoved)) }
        guard model.isGit else { return .failure(.init(message: OverlayHtmlError.folderWithoutGit)) }
        let on = mode.desiredValue(current: model.showsDiff)
        setDiff(on)
        await finishOpening()
        return closed || model.showsDiff != on ? .failure(.init(message: OverlayHtmlError.folderMoved)) : .success(on)
    }

    private func refusal(_ path: String) -> String? {
        let entry = model.tree.entry(path)
        if entry?.kind == .repository { return "A repository of its own, not part of this one" }
        return entry?.mark == .deleted ? "Deleted" : nil
    }

    private func show(_ path: String, file: String?, changes: FileChanges?) {
        let isSame = path == model.shownPath, diff = changes?.diff
        model.changeNote = changes?.note
        shownFile = file ?? reader.root + "/" + path
        let refusal = diff != nil ? nil : refusal(path) ?? (file == nil ? "Outside the folder, not shown" : nil)
        if isSame, refusal == nil, let preview, preview.page?.overlay.showsChanges == (diff != nil) {
            preview.page?.nativeText?.changes = diff
            if diff != nil || preview.stamp != stamp { preview.reload(at: stamp) }
            return reportShown()
        }
        // the file and its changes trade places, the keys staying where the user had them
        let takesKeys = isSame && preview?.page?.holdsFocus == true
        let back = isSame && refusal == nil && diff == nil ? parked : nil
        if isSame, diff != nil, preview?.state == .loaded {
            detach()
            parked = preview
            parked?.page?.setOnScreen(false)
            preview = nil
        } else {
            retire()
            if back == nil { closeParked() }
        }
        model.shownPath = path
        let source: HtmlSource? = diff != nil ? .text(path: shownFile ?? path, line: nil) : refusal == nil ? file.map(FileTreeReader.source) : nil
        guard let store, let overlay = store.pickFile(id, source, changes: diff != nil) else { return }
        self.overlay = overlay
        guard refusal == nil, let picked = overlay.pickedPage(state: .loading, error: nil) else {
            model.message = refusal
            entersText = false
            return reportShown()
        }
        reportShown()
        if takesKeys { entersText = true }
        if let back { return unpark(back, zoom: HtmlOverlayRegistry.shared.zoom(of: overlay)) }
        let preview = FilePreview(files: self, store: store, stamp: stamp)
        self.preview = preview
        let page = HtmlOverlayRegistry.shared.pickedPage(for: picked, sink: preview, store: store, backgroundColor: backgroundColor, theme: theme)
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

    private func unpark(_ back: FilePreview, zoom: Double) {
        parked = nil
        preview = back
        guard let page = back.page else { return }
        page.applyTheme(theme)
        page.setZoom(zoom)
        attach(page)
        page.nativeText?.resume()
        if let overlay = store?.htmlOverlay(withID: id) { self.overlay = overlay }
        fileLoaded(back, error: nil)
        if back.stamp != stamp { back.reload(at: stamp) }
    }

    private func closeParked() {
        parked?.page?.close()
        parked = nil
    }

    // Tab leads back to the tree, and Esc closes an open filter before the page
    private func wire(_ page: any OverlayPage) {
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
            web.webView.onKey = { [weak self] in self?.pageKey($0) == true }
            web.webView.onCancel = { [weak self, weak web] in
                guard let web, web.webView.window?.firstResponder === web.webView else { return }
                self?.cancel()
            }
        }
    }

    // the keys the tree and the file share
    private func pageKey(_ event: NSEvent) -> Bool {
        if FilesView.switches(event) { focusTree(); return true }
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
            guard !event.modifierFlags.contains(.shift) else { return false }
            switch Self.letter(of: event) {
            case "j": move(by: 1, repeated: repeated)
            case "k": move(by: -1, repeated: repeated)
            case "h": setOpen { $0.stepOut() }
            case "l": setOpen { $0.stepIn() }
            case "/": focusFilter()
            case "d" where model.isGit: if !repeated { setDiff(!model.showsDiff) }
            default: return false
            }
        }
        return true
    }

    // one layer a press: the filter first, then the page
    private func cancel() {
        guard !GhosttySurfaceView.paletteOwnsFocus(in: filesView.window) else { return }
        if model.tree.filter.isEmpty || filesView.pageHidden?() == true { store?.escapeHtmlOverlay(id) } else { closeFilter() }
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
        guard let shown else { return }
        filesView.window?.makeFirstResponder(shown.focusView)
    }

    /// treeLostKeys drops a move into the text that waits for its file: the keys are elsewhere by now.
    func treeLostKeys() { entersText = false }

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
        (preview?.page?.view as? HtmlOverlayWebView)?.toolTipsShown = toolTips
    }

    func setOnScreen(_ onScreen: Bool) {
        let was = self.onScreen
        self.onScreen = onScreen
        preview?.page?.setOnScreen(onScreen)
        if !onScreen { next?.cancel() } else if !was, listed { list() }
    }

    func setDropsEnabled(_ enabled: Bool) {
        dropsEnabled = enabled
        filesView.setDropsEnabled(enabled)
        preview?.page?.setDropsEnabled(enabled)
    }

    func applyTheme(_ theme: HtmlOverlayTheme) {
        self.theme = theme
        model.theme = NativeTextTheme(theme, zoom: 1)
        filesView.paint()
        preview?.page?.applyTheme(theme)
    }

    func setZoom(_ zoom: Double) { preview?.page?.setZoom(zoom) }

    func navigate(_ navigation: HtmlNavigation) -> String? {
        shown?.navigate(navigation) ?? (shown == nil ? OverlayHtmlError.notRealized : nil)
    }

    func copyLink() {
        HtmlOverlayRegistry.shared.sharing.copy(URL(fileURLWithPath: overlay.current?.page ?? reader.root).absoluteString)
    }

    func retryClose(in _: any HtmlPageSink) {}

    func close() {
        guard !closed else { return }
        closed = true
        next?.cancel()
        HtmlOverlayRegistry.shared.places?.save()
        endOpening()
        retire()
        closeParked()
        filesView.onKey = nil
        filesView.onCancel = nil
        filesView.onFocus = nil
        filesView.onUserInput = nil
    }
}

extension FilesPage: PageFields {
    private func isFilter(_ editor: NSTextView) -> Bool {
        editor.isFieldEditor && (editor.delegate as? NSView)?.isDescendant(of: filesView.tree) == true
    }

    func holdsField(_ editor: NSTextView) -> Bool { isFilter(editor) || model.text?.holdsField(editor) == true }

    func isNoteEditor(_ editor: NSTextView) -> Bool { model.text?.isNoteEditor(editor) == true }

    func fieldShows(_ text: String, in editor: NSTextView) -> Bool {
        isFilter(editor) ? model.tree.filter == text : model.text?.fieldShows(text, in: editor) == true
    }
}

/// FilePreview stands between a picked file's page and the model: the file's own load state stays here, since a file that
/// cannot be shown never fails the folder's page, and a page already replaced reports nothing.
@MainActor
final class FilePreview: HtmlPageSink {
    private weak var files: FilesPage?
    private weak var store: AppStore?
    var page: (any OverlayPage)?
    private(set) var state = HtmlLoadState.loading
    /// stamp is the version of the file the page read.
    private(set) var stamp: BoundedFile.FileStamp?
    private var error: String?
    private var reloads = 0
    // a parked page keeps quiet, since the one in its place answers to the same id
    private var live: AppStore? { files?.holds(self) == true ? store : nil }

    init(files: FilesPage, store: AppStore, stamp: BoundedFile.FileStamp?) {
        self.files = files
        self.store = store
        self.stamp = stamp
    }

    /// apply passes on the part of the folder page's state that is this file's.
    func apply(_ overlay: HtmlOverlay) {
        guard let page, var picked = overlay.pickedPage(state: state, error: error), picked.source == page.overlay.source,
              picked.showsChanges == page.overlay.showsChanges else { return }
        picked.reloadRevision += reloads
        page.apply(picked)
    }

    /// reload reads the file, now at `stamp`, again and keeps the place in it.
    func reload(at stamp: BoundedFile.FileStamp?) {
        self.stamp = stamp
        reloads += 1
        if let files { apply(files.overlay) }
    }

    func setHtmlLoadState(_: UUID, state: HtmlLoadState, error: String?) {
        // a reload keeps what is on screen until its answer comes
        if state == .loading { return }
        self.state = state
        self.error = error
        files?.fileLoaded(self, error: error)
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

/// FilesView is a Files page's view: the tree, the handle between, and the file's own view over the message shown without
/// one. It is the first responder while the tree has the keys.
@MainActor
final class FilesView: NSView, OverlayPageView, ListDividerHost {
    private let model: FilesModel
    let tree: NSHostingView<FilesTreeView>
    private let message: NSHostingView<FilesMessage>
    private let divider = ListDivider()
    private var file: NSView?
    private var droppedKeys = Set<UInt16>()
    private var dropsEnabled = false
    var onKey: ((NSEvent) -> Bool)?
    var onCancel: (() -> Void)?
    var onFocus: (() -> Void)?
    var onUserInput: (() -> Void)?
    /// pageHidden is true while the failure covers the page.
    var pageHidden: (() -> Bool)?
    var filterFocused = false { didSet { markFocus() } }
    private var treeFocused = false { didSet { markFocus() } }
    var showsFile = false { didSet { file?.isHidden = !showsFile } }
    var takesPointer: Bool { model.takesPointer }

    init(model: FilesModel) {
        self.model = model
        tree = NSHostingView(rootView: FilesTreeView(model: model))
        message = NSHostingView(rootView: FilesMessage(model: model))
        super.init(frame: .zero)
        clipsToBounds = true
        tree.sizingOptions = []
        message.sizingOptions = []
        addSubview(message)
        divider.follow(tree, in: self, above: message)
        paint()
    }

    required init?(coder: NSCoder) { nil }

    /// switches is true for the key that moves between the tree and the file.
    static func switches(_ event: NSEvent) -> Bool {
        event.keyCode == 48 && event.modifierFlags.isDisjoint(with: [.command, .control, .option])
    }

    func setFile(_ view: NSView?) {
        file?.removeFromSuperview()
        file = view
        showsFile = false
        guard let view else { return }
        addSubview(view, positioned: .above, relativeTo: message)
        // changes already at hand are shown before the next layout pass, and their first jump needs the page's height
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func paint() { appearance = NSAppearance(named: model.theme.syntax.isDark ? .darkAqua : .aqua) }

    private func markFocus() {
        let focused = treeFocused || filterFocused
        if model.focused != focused { model.focused = focused }
    }

    override func layout() {
        super.layout()
        let width = ListWidth.shared.drawn(in: bounds.width), rest = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
        divider.place(tree, width: width, height: bounds.height)
        message.frame = rest
        file?.frame = rest
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        treeFocused = true
        onFocus?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        treeFocused = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        onUserInput?()
        if event.isARepeat, HtmlOverlayWebView.cancels(event) { return }
        guard HtmlOverlayWebView.drops(event, hidden: pageHidden?() == true, keys: &droppedKeys) else {
            if onKey?(event) != true { interpretKeyEvents([event]) }
            return
        }
        if HtmlOverlayWebView.cancels(event, hidden: true) { onCancel?() }
    }

    override func keyUp(with event: NSEvent) {
        if droppedKeys.remove(event.keyCode) == nil { super.keyUp(with: event) }
    }

    // a key with no use here is dropped without the system's beep, as the text's own unused keys are
    override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) { cancelOperation(nil) }
    }

    override func insertText(_: Any) {}

    override func cancelOperation(_: Any?) {
        guard window?.firstResponder === self else { return }
        onCancel?()
    }

    func setDropsEnabled(_ enabled: Bool) {
        guard enabled != dropsEnabled else { return }
        dropsEnabled = enabled
        if enabled { registerForDraggedTypes(NativeTextView.dropTypes) } else { unregisterDraggedTypes() }
    }

    // a shown page takes no drop, and refusing here keeps it from the terminal beneath
    override func draggingEntered(_: any NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_: any NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_: any NSDraggingInfo) -> Bool { false }
}
