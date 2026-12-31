import agtermCore
import Foundation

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
    /// isReady is true once the page read the file, or could not, since the last reload.
    private(set) var isReady = false
    private var waits: [CheckedContinuation<Void, Never>] = []
    // a parked page keeps quiet, since the one in its place answers to the same id
    private var live: AppStore? { files?.holds(self) == true ? store : nil }

    init(files: FilesPage, store: AppStore, stamp: BoundedFile.FileStamp?) {
        self.files = files
        self.store = store
        self.stamp = stamp
    }

    /// apply passes on the part of the folder page's state that is this file's, and returns false when that is another file's.
    @discardableResult
    func apply(_ overlay: HtmlOverlay) -> Bool {
        guard let page, var picked = overlay.pickedPage(state: state, error: error), picked.source == page.overlay.source,
              picked.showsChanges == page.overlay.showsChanges else { return false }
        picked.reloadRevision += reloads
        page.apply(picked)
        return true
    }

    /// reload reads the file, now at `stamp`, again and keeps the place in it.
    func reload(at stamp: BoundedFile.FileStamp?) {
        self.stamp = stamp
        reloads += 1
        if let files, apply(files.overlay) { isReady = false }
    }

    /// ready waits until the page takes steps through its text, and returns true when it had to. A web page takes none.
    func ready() async -> Bool {
        guard !isReady, page?.nativeText != nil else { return false }
        await withCheckedContinuation { waits.append($0) }
        return true
    }

    /// keepText follows the page having the text it stays with, a newer one given up included.
    func keepText() {
        isReady = true
        release()
    }

    /// release lets go of what waits for a page that left.
    func release() {
        let waits = waits
        self.waits = []
        for wait in waits { wait.resume() }
    }

    func setHtmlLoadState(_: UUID, state: HtmlLoadState, error: String?) {
        // a reload keeps what is on screen until its answer comes
        if state == .loading { return }
        self.state = state
        self.error = error
        keepText()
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
