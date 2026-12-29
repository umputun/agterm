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
    private let reader: FileTreeReader
    private weak var store: AppStore?
    private var theme: HtmlOverlayTheme
    private var appliedRevision: Int
    private var closed = false
    private var onScreen = true
    private var dropsEnabled = true
    private var isGit = true
    /// listing counts the reads of the folder, so an older answer is dropped.
    private var listing = 0
    private var listed = false
    /// opening is the file on its way to the screen; a move elsewhere in the tree ends it.
    private var opening: (path: String, task: Task<Void, Never>)?
    private var preview: FilePreview?
    private var shownFile: String?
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
        wire(to: store)
        list()
    }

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
        list()
    }

    // MARK: - the folder

    // the first report waits a turn: the page is built while SwiftUI evaluates the strip that shows it
    private func list() {
        listing += 1
        let listing = listing, reader = reader, open = model.tree.open, whole = !model.tree.filter.isEmpty
        Task { [weak self] in
            let result = await Self.apart { reader.list(open: open, whole: whole).map { ($0, FileTree.Nodes($0)) } }
            guard let self, listing == self.listing, !closed else { return }
            switch result {
            case .success(let (found, nodes)):
                isGit = found.isGit
                model.branch = found.branch
                model.note = found.note
                listed = true
                model.tree.take(nodes)
                store?.setHtmlLoadState(id, state: .loaded, error: nil)
                // the filter was typed while only the open folders were being read
                if !isGit, !whole, !model.tree.filter.isEmpty { return self.list() }
                settle()
            case .failure(let failure):
                guard listed else { return store?.setHtmlLoadState(id, state: .failed, error: failure.message) ?? () }
                model.note = "\(failure.message); the list is old"
                store?.setHtmlLoadState(id, state: .loaded, error: nil)
                reportShown()
            }
        }
    }

    // a selected file is the one shown, and beside a selected folder the last file stays while it exists
    private func settle() {
        let row = model.tree.selectedRow, picked = row?.kind == .folder ? nil : row?.path
        if let opening, opening.path == picked { return }
        opening?.task.cancel()
        opening = nil
        if let picked, picked != model.shownPath { return openSelected(after: model.tree.filter.isEmpty ? nil : .milliseconds(150)) }
        guard let path = model.shownPath else { return }
        if model.tree.lacks(path) || model.tree.entry(path)?.kind == .folder {
            retire()
            model.shownPath = nil
            shownFile = nil
            model.message = Self.nothingPicked
            if let overlay = store?.pickFile(id, nil) { self.overlay = overlay }
        } else if preview == nil || refusal(path) != nil {
            return open(path)
        }
        reportShown()
    }

    // a reload forgets the page's current file, which Copy Link and the read-back name
    private func reportShown() {
        store?.setHtmlPage(id, shownFile.map { HtmlPageInfo(page: $0, title: nil, canGoBack: false, canGoForward: false) })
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
        model.tree.setFilter(text)
        if !isGit, began || text.isEmpty { list() }
        if !text.isEmpty { openSelected(after: .milliseconds(150)) }
    }

    /// move steps the selection and opens the file it reaches, a held key only the one it stops at.
    func move(by step: Int, repeated: Bool) {
        model.tree.move(by: step)
        openSelected(after: repeated ? .milliseconds(100) : nil)
    }

    func clicked(_ row: FileTree.Row) {
        filesView.onUserInput?()
        store?.pageTaken(id)
        focusTree()
        model.tree.select(row.path)
        if row.kind == .folder { setOpen { $0.setOpen(row.path, !row.isOpen) } } else { openSelected() }
    }

    private func setOpen(_ change: (inout FileTree) -> Void) {
        let open = model.tree.open
        change(&model.tree)
        // outside git a folder is read once it opens
        if !isGit, !model.tree.open.isSubset(of: open) { list() }
        openSelected()
    }

    // MARK: - the file

    private func openSelected(after delay: Duration? = nil) {
        opening?.task.cancel()
        opening = nil
        if model.tree.selected != model.shownPath { entersText = false }
        guard let row = model.tree.selectedRow, row.kind != .folder, row.path != model.shownPath else { return }
        open(row.path, after: delay)
    }

    private func open(_ path: String, after delay: Duration? = nil) {
        let reader = reader
        let task = Task { [weak self] in
            if let delay { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let file = await Self.apart { reader.locate(path) }
            guard let self, !Task.isCancelled, !closed else { return }
            opening = nil
            show(path, file: file)
        }
        opening = (path, task)
    }

    private func refusal(_ path: String) -> String? {
        let entry = model.tree.entry(path)
        if entry?.kind == .repository { return "A repository of its own, not part of this one" }
        return entry?.mark == .deleted ? "Deleted" : nil
    }

    private func show(_ path: String, file: String?) {
        retire()
        model.shownPath = path
        shownFile = file ?? reader.root + "/" + path
        let refusal = refusal(path) ?? (file == nil ? "Outside the folder, not shown" : nil)
        let source = refusal == nil ? file.map(FileTreeReader.source) : nil
        guard let store, let overlay = store.pickFile(id, source) else { return }
        self.overlay = overlay
        reportShown()
        guard refusal == nil, let picked = overlay.pickedPage(state: .loading, error: nil) else {
            model.message = refusal
            entersText = false
            return
        }
        let preview = FilePreview(files: self, store: store)
        self.preview = preview
        let page = HtmlOverlayRegistry.shared.pickedPage(for: picked, sink: preview, store: store, backgroundColor: backgroundColor, theme: theme)
        preview.page = page
        wire(page)
        page.setOnScreen(onScreen)
        page.setDropsEnabled(dropsEnabled)
        model.text = page.nativeText
        page.nativeText?.bar.toolTipsShown = model.toolTipsShown
        setPointer(toolTips: model.toolTipsShown, taken: model.takesPointer)
        filesView.setFile(page.view)
    }

    // Tab leads back to the tree, and Esc closes an open filter before the page
    private func wire(_ page: any OverlayPage) {
        if let text = page.nativeText {
            let key = text.textView.body.onKey
            text.textView.body.onKey = { [weak self] event in
                if FilesView.switches(event) {
                    self?.focusTree()
                    return true
                }
                return key?(event) ?? false
            }
            text.textView.body.onCancel = { [weak self, weak text] in
                guard let text, !GhosttySurfaceView.paletteOwnsFocus(in: text.textView.window), !text.stepBack() else { return }
                self?.cancel()
            }
        } else if let web = page as? HtmlOverlayPage {
            web.webView.onTab = { [weak self] in self?.focusTree() }
            web.webView.onCancel = { [weak self, weak web] in
                guard let web, web.webView.window?.firstResponder === web.webView else { return }
                self?.cancel()
            }
        }
    }

    /// fileLoaded hears the file's page get something to show, or fail.
    func fileLoaded(_ preview: FilePreview, error: String?) {
        guard preview === self.preview, let page = preview.page else { return }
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
        if entersText, model.focused { focusText() }
    }

    private func retire() {
        guard let page = preview?.page else { return }
        if page.holdsFocus { focusTree() }
        preview = nil
        model.text = nil
        model.message = nil
        filesView.setFile(nil)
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
            // the shifted letters stay free
            guard !event.modifierFlags.contains(.shift) || event.characters == "/" else { return false }
            if event.characters == "/" { focusFilter(); return true }
            switch chordKey(forKeyCode: event.keyCode, produced: event.charactersIgnoringModifiers, layoutIsASCIICapable: KeyboardLayout.isASCIICapable) {
            case "j": move(by: 1, repeated: repeated)
            case "k": move(by: -1, repeated: repeated)
            case "h": setOpen { $0.stepOut() }
            case "l": setOpen { $0.stepIn() }
            case "/": focusFilter()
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
        if let row = model.tree.selectedRow, row.kind != .folder, row.path != model.shownPath {
            if opening == nil { open(row.path) }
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
        self.onScreen = onScreen
        preview?.page?.setOnScreen(onScreen)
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
        opening?.task.cancel()
        retire()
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
    private var error: String?

    init(files: FilesPage, store: AppStore) {
        self.files = files
        self.store = store
    }

    /// apply passes on the part of the folder page's state that is this file's.
    func apply(_ overlay: HtmlOverlay) {
        if let page, let picked = overlay.pickedPage(state: state, error: error), picked.source == page.overlay.source { page.apply(picked) }
    }

    func setHtmlLoadState(_: UUID, state: HtmlLoadState, error: String?) {
        // a reload keeps what is on screen until its answer comes
        if state == .loading { return }
        self.state = state
        self.error = error
        files?.fileLoaded(self, error: error)
    }

    func setHtmlPage(_: UUID, _: HtmlPageInfo?) {}
    func pageShown(_ id: UUID) -> Bool { store?.pageShown(id) == true }
    func closePageOnRequest(_ id: UUID) -> Bool { store?.closePageOnRequest(id) == true }
    func setTextSearch(_ id: UUID, query: String) -> Int? { store?.setTextSearch(id, query: query) }
    func setTextSearchReport(_ id: UUID, revision: Int, query: String, matches: Int, current: Int) {
        store?.setTextSearchReport(id, revision: revision, query: query, matches: matches, current: current)
    }
    func setTextChangesReport(_ id: UUID, changes: TextChanges?) { store?.setTextChangesReport(id, changes: changes) }
    func setTextFilesReport(_ id: UUID, files: TextFiles?) { store?.setTextFilesReport(id, files: files) }
    func setTextWrap(_ id: UUID, wrapped: Bool) { store?.setTextWrap(id, wrapped: wrapped) }
    func setTextExpand(_ id: UUID, expanded: Bool) { store?.setTextExpand(id, expanded: expanded) }
    func setTextLogFollowing(_ id: UUID, following: Bool) { store?.setTextLogFollowing(id, following: following) }
    func setTextLogReport(_ id: UUID, _ report: TextLogReport) { store?.setTextLogReport(id, report) }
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
        layoutSubtreeIfNeeded()
        needsLayout = true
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
