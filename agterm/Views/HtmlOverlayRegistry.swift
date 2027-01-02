import AppKit
import WebKit
import agtermCore

/// HtmlOverlayRegistry owns the page of every open HTML overlay, web or native text, keyed by the page's id rather than
/// by a host view or a pane, so a page survives remounts, session switches, pane swaps and the soft-close
/// window. It drops a page only when the model releases it through `HtmlOverlayReleases`, when `open` puts a held review in
/// the place of its stand-in, or at once when `viewPage` built it for an overlay that has left its slot.
@MainActor
final class HtmlOverlayRegistry {
    static let shared = HtmlOverlayRegistry()
    /// browser receives every URL a page hands off; pages created later use whatever is set here.
    var browser: any HtmlBrowser = SystemBrowser()
    var sharing: any HtmlSharing = SystemHtmlSharing()
    var heldReviews = HeldReviews.shared
    var openingCheck = Duration.milliseconds(1500)
    /// zoom is the zoom of web pages, pictures and PDFs, pushed by `SettingsModel`.
    private(set) var zoom = 1.0
    /// viewerZoom is the size factor of text viewers and reviews, pushed with `zoom`.
    private(set) var viewerZoom = 1.0
    /// dispatch runs the requests pages send; `ControlServer` supplies it, and pages read it when a request arrives.
    var dispatch: HtmlBridgeDispatch?
    /// windowID names the window a store belongs to, so a page's untargeted request stays in its own window.
    var windowID: (@MainActor (AppStore) -> String?)?
    /// closePageSession returns whether a page row's close was handled, a cancelled confirmation included.
    var closePageSession: (@MainActor (AppStore, UUID) -> Bool)?
    /// returnCtrlTab takes a Ctrl-Tab a page left unused, true with Shift held.
    var returnCtrlTab: (@MainActor (HtmlOverlayWebView, Bool) -> Void)?
    /// profile names the saved browser store of this state directory; setting it drops the store built
    /// from the one before.
    var profile: BrowserProfile? { didSet { persistentStore = nil } }
    private var persistentStore: WKWebsiteDataStore?
    /// removeWebsiteData empties a store and returns once WebKit is done.
    var removeWebsiteData: @MainActor (WKWebsiteDataStore) async -> Void = {
        await $0.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
    // the main actor is free while WebKit removes data, so a page opened then would write into the store
    // being emptied
    private var clearing = false
    private var pages: [UUID: any OverlayPage] = [:]
    private var appearanceObserver: NSObjectProtocol?

    /// install connects the model's release signal and the theme refresh; called once at launch.
    func install() {
        HtmlOverlayReleases.shared.onRelease = { [weak self] in self?.release($0) }
        ListWidth.shared.onChange = { [weak self] in self?.pages.values.forEach { $0.view.needsLayout = true } }
        guard appearanceObserver == nil else { return }
        appearanceObserver = NotificationCenter.default.addObserver(forName: .agtermAppearanceChanged, object: nil,
                                                                    queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshThemes() }
        }
    }

    /// page returns the live page for `overlay`, creating and loading it on first use: a native page for a text
    /// or markdown file, a web page otherwise. `backgroundColor` is the overlay's `--background-color`, which replaces the theme
    /// background. `replica` is the way back to the Mac that opened a page shown here for it.
    func page(for overlay: HtmlOverlay, store: AppStore, backgroundColor: String? = nil,
              replica: HtmlReplicaLink? = nil) -> any OverlayPage {
        if let page = pages[overlay.id] { return page }
        if let review = overlay.source.reviewID, heldReviews.held.contains(review) {
            let page = HeldReviewPage(overlay: overlay, store: store, backgroundColor: backgroundColor, theme: theme(backgroundColor: backgroundColor),
                                      replica: replica)
            pages[overlay.id] = page
            return page
        }
        // a view can still ask for the page of a review that moved, whose mark is the new page's
        if let review = overlay.source.reviewID, store.pageShown(overlay.id) {
            heldReviews.begin(review, on: overlay.id)
            finishOnceOpen(review, on: overlay.id, store: store)
        }
        if let root = overlay.source.folderRoot {
            let page = FilesPage(overlay: overlay, root: root, store: store, backgroundColor: backgroundColor, theme: theme(backgroundColor: backgroundColor),
                                 replica: replica)
            pages[overlay.id] = page
            return page
        }
        guard NativeTextPage.shows(overlay) else {
            return makePage(for: overlay, store: store, backgroundColor: backgroundColor, replica: replica) { $0.wire(to: store) }
        }
        let page = NativeTextPage(overlay: overlay, sink: store, backgroundColor: backgroundColor,
                                  theme: theme(backgroundColor: backgroundColor), zoom: viewerZoom, replica: replica,
                                  browser: browser)
        page.wire(to: store)
        pages[overlay.id] = page
        return page
    }

    func open(_ page: HeldReviewPage, in store: AppStore) {
        guard pages[page.id] === page, let review = page.overlay.source.reviewID else { return }
        page.close()
        pages[page.id] = nil
        heldReviews.open(review)
        _ = self.page(for: page.overlay, store: store, backgroundColor: page.backgroundColor, replica: page.replica)
    }

    // loaded can precede drawing, and hidden pages may never draw, so the mark stays for one more check
    private func finishOnceOpen(_ review: UUID, on page: UUID, store: AppStore) {
        Task { [weak self, weak store, openingCheck] in
            var wasOpen = false
            while true {
                try? await Task.sleep(for: openingCheck)
                guard let self else { return }
                guard let shown = pages[page], let store else { return heldReviews.finish(review, on: page) }
                let isOpen = !isOpening(shown, store.htmlOverlay(withID: page)?.loadState)
                if wasOpen, isOpen { return heldReviews.finish(review, on: page) }
                wasOpen = isOpen
            }
        }
    }

    // loaded is a folder's tree without its file, a rendered page's shell, and a remote diff before its whole files
    private func isOpening(_ page: any OverlayPage, _ state: HtmlLoadState?) -> Bool {
        guard state == .loaded else { return state == .loading }
        return switch page {
        case let files as FilesPage: files.isOpening
        case let web as HtmlOverlayPage: web.reviewPage?.isFilled == false
        default: page.nativeText?.busy == true
        }
    }

    /// viewPage is `page(for:)` for a view, which can still draw an overlay that has left its slot. A page made for one is
    /// closed at once, or it would run unseen and could take a review from the page that shows it.
    func viewPage(for overlay: HtmlOverlay, store: AppStore, backgroundColor: String?) -> any OverlayPage {
        if let page = pages[overlay.id] { return page }
        let page = page(for: overlay, store: store, backgroundColor: backgroundColor)
        if !store.pageShown(overlay.id) { release(overlay.id) }
        return page
    }

    /// panelPage is `page(for:)` for a window's sidebar panel, which is always a web page.
    func panelPage(for overlay: HtmlOverlay, store: AppStore) -> HtmlOverlayPage {
        makePage(for: overlay, store: store) { $0.wirePanel(to: store) }
    }

    /// pickedPage builds the page of the file picked on a Files page. It is that page's own: never registered here, and
    /// closed by it.
    func pickedPage(for overlay: HtmlOverlay, sink: any HtmlPageSink, store: AppStore, files: FilesPage,
                    place: FolderReviewPlace?) -> any OverlayPage {
        let backgroundColor = files.backgroundColor, theme = theme(backgroundColor: backgroundColor), replica = files.replica
        if NativeTextPage.shows(overlay) {
            let page = NativeTextPage(overlay: overlay, sink: sink, backgroundColor: backgroundColor, theme: theme, zoom: viewerZoom,
                                      replica: replica, browser: browser, place: place)
            page.wire(to: store)
            return page
        }
        let page = HtmlOverlayPage(overlay: overlay, sink: sink, backgroundColor: backgroundColor, theme: theme, browser: browser,
                                   sharing: sharing, storage: .ready(.nonPersistent()), replica: replica) { $0.wire(to: store) }
        page.setZoom(zoom)
        return page
    }

    /// cardsPage builds the page with the cards of a file that has no text of its own, which reports nothing.
    func cardsPage(_ place: FolderReviewPlace, store: AppStore, files: FilesPage) -> NativeTextPage {
        var overlay = HtmlOverlay(source: .text(path: "", line: nil), id: files.id)
        overlay.loadState = .loaded
        let page = NativeTextPage(overlay: overlay, sink: nil, backgroundColor: files.backgroundColor, theme: theme(backgroundColor: files.backgroundColor),
                                  zoom: viewerZoom, replica: files.replica, browser: browser, place: place)
        page.wire(to: store)
        return page
    }

    // prepare runs before the first load, so a panel page refuses focus before its autofocus can ask for it
    private func makePage(for overlay: HtmlOverlay, store: AppStore, backgroundColor: String? = nil,
                          replica: HtmlReplicaLink? = nil, prepare: (HtmlOverlayPage) -> Void) -> HtmlOverlayPage {
        if let page = pages[overlay.id] as? HtmlOverlayPage { return page }
        let page = HtmlOverlayPage(overlay: overlay, sink: store, backgroundColor: backgroundColor,
                                   theme: theme(backgroundColor: backgroundColor), browser: browser, sharing: sharing,
                                   storage: storage(for: overlay), replica: replica, prepare: prepare)
        page.setZoom(zoom(of: overlay))
        pages[overlay.id] = page
        return page
    }

    /// persistentStoreFailure builds the saved store on first use and says why it cannot be used, nil when
    /// it can. The open adapter asks before it accepts a persistent page, so the refusal reaches the caller.
    func persistentStoreFailure() -> String? {
        if clearing { return BrowserClearError.clearing }
        guard persistentStore == nil else { return nil }
        guard let profile else { return OverlayHtmlError.persistentUnavailable }
        do {
            persistentStore = WKWebsiteDataStore(forIdentifier: try profile.identifier())
            return nil
        } catch let failure as BrowserProfile.Failure {
            return failure.description
        } catch {
            return error.localizedDescription
        }
    }

    /// clearPersistentStore removes everything the saved store holds and says why it could not, nil when it
    /// did. A profile never created has nothing to remove and is not created for it. A registered persistent
    /// page blocks it, a soft-closed one included: its login lives in memory and would be written back.
    func clearPersistentStore() async -> String? {
        if clearing { return BrowserClearError.clearing }
        let open = pages.values.filter(\.usesSavedStore).count
        if open > 0 { return BrowserClearError.pagesOpen(open) }
        guard let profile else { return OverlayHtmlError.persistentUnavailable }
        do {
            guard try profile.existingIdentifier() != nil else { return nil }
        } catch let failure as BrowserProfile.Failure {
            return failure.description
        } catch {
            return error.localizedDescription
        }
        if let failure = persistentStoreFailure() { return failure }
        guard let persistentStore else { return OverlayHtmlError.persistentUnavailable }
        clearing = true
        defer { clearing = false }
        await removeWebsiteData(persistentStore)
        return nil
    }

    // a persistent page whose store cannot be used gets no store at all: an in-memory one would hold a
    // login the user asked to keep
    private func storage(for overlay: HtmlOverlay) -> HtmlOverlayPage.Storage {
        guard overlay.persistent, case .url = overlay.source else { return .ready(.nonPersistent()) }
        if let failure = persistentStoreFailure() { return .unavailable(failure) }
        return persistentStore.map(HtmlOverlayPage.Storage.ready) ?? .unavailable(OverlayHtmlError.persistentUnavailable)
    }

    func setZoom(_ zoom: Double, viewers: Double) {
        self.zoom = zoom
        viewerZoom = viewers
        for page in pages.values { page.setZoom(self.zoom(of: page.overlay)) }
    }

    func zoom(of overlay: HtmlOverlay) -> Double { overlay.shown.kind.isText ? viewerZoom : zoom }

    /// theme is the terminal theme's colors as a page's default style, the overlay's own background first.
    func theme(backgroundColor: String?) -> HtmlOverlayTheme {
        let background = backgroundColor.flatMap { NSColor(agtermHex: $0) } ?? GhosttyApp.shared.terminalBackgroundColor
            ?? NSColor(srgbRed: 0.157, green: 0.173, blue: 0.204, alpha: 1)
        let foreground = GhosttyApp.shared.terminalForegroundColor ?? .white
        let srgb = background.usingColorSpace(.sRGB) ?? background
        return HtmlOverlayTheme(background: background.agtermHexString ?? "", foreground: foreground.agtermHexString ?? "",
                                sidebarBackground: GhosttyApp.shared.sidebarBackgroundColor?.agtermHexString,
                                dark: ThemeBrightness.isDark(red: srgb.redComponent, green: srgb.greenComponent,
                                                             blue: srgb.blueComponent),
                                palette: GhosttyApp.shared.terminalPalette)
    }

    private func refreshThemes() {
        for page in pages.values { page.applyTheme(theme(backgroundColor: page.backgroundColor)) }
    }

    func existing(_ id: UUID) -> (any OverlayPage)? { pages[id] }

    /// existingWeb is `existing` for a caller that needs the web view: page read, insert and the sidebar panel.
    func existingWeb(_ id: UUID) -> HtmlOverlayPage? { pages[id] as? HtmlOverlayPage }

    func release(_ id: UUID) {
        guard let page = pages.removeValue(forKey: id) else { return }
        page.close()
        if let review = page.overlay.source.reviewID { heldReviews.finish(review, on: id) }
    }

    /// focusCover gives first responder to the page covering `session` and returns true when a page
    /// covers it, mounted or not: the caller must then leave the hidden terminal beneath alone. `field` puts the keyboard
    /// in a field instead when it is that page's.
    @discardableResult func focusCover(of session: Session, placing field: PageFieldReturn? = nil) -> Bool {
        guard let overlay = session.topmostHtmlOverlay else { return false }
        if let page = pages[overlay.id], let window = page.view.window, !page.holdsFocus,
           !GhosttySurfaceView.paletteOwnsFocus(in: window), !page.deferFocusToAsk(in: session) {
            if let field, field.page == overlay.id { field.focus() } else { window.makeFirstResponder(page.focusView) }
        }
        return true
    }

    /// overlay is the page `responder` is in, nil outside every page.
    func overlay(holding responder: NSResponder?) -> HtmlOverlay? {
        guard let view = responder as? NSView else { return nil }
        return pages.values.first { view.isDescendant(of: $0.view) }?.overlay
    }

    /// fieldReturn is `OverlayPage.fieldReturn` of the page `holder` is in.
    func fieldReturn(to holder: NSView) -> PageFieldReturn? {
        pages.values.first { holder.isDescendant(of: $0.view) }?.fieldReturn()
    }

    /// typedPage is the page `holder` is in, when text is being typed there.
    func typedPage(_ holder: NSView) -> UUID? {
        pages.first { holder.isDescendant(of: $1.view) && (KeyboardMonitor.editsText(holder) || $1.reviewed?.isWriting == true) }?.key
    }

    /// coverHoldsFocus says whether the page covering `session` has the keyboard.
    func coverHoldsFocus(of session: Session) -> Bool {
        session.topmostHtmlOverlay.flatMap { pages[$0.id] }?.holdsFocus == true
    }

    /// refocus returns the keyboard to whatever covers `session` after a cover closed or changed.
    func refocus(_ session: Session) {
        if focusCover(of: session) { return }
        (session.topmostSurface as? GhosttySurfaceView)?.focusAfterReparent()
    }

    /// navigate shares the toolbar's history and hand-off actions with the control API.
    func navigate(_ id: UUID, _ navigation: HtmlNavigation) -> String? {
        guard let page = pages[id] else { return OverlayHtmlError.notRealized }
        return page.navigate(navigation)
    }

    func copyLink(_ id: UUID) {
        pages[id]?.copyLink()
    }

    /// retryPageCloses asks again for every page row close of `store` that a pending picker refused.
    func retryPageCloses(in store: AppStore) {
        for page in pages.values { page.retryClose(in: store) }
    }

    /// reload is the other shared path: the toolbar reloads the current page, `session.overlay.reload` either.
    /// A page already shown reloads now, even with its pane hidden and no host to push the new revision.
    @discardableResult func reload(sessionID: UUID, pane: OverlayPane?, target: HtmlReloadTarget,
                                   store: AppStore) -> HtmlOverlayCommandFailure? {
        if let failure = store.reloadHtmlOverlay(sessionID, pane: pane, target: target) { return failure }
        let session = store.session(withID: sessionID)
        if let overlay = pane.map({ session?.paneOverlay($0)?.html }) ?? session?.htmlOverlay {
            pages[overlay.id]?.apply(overlay)
        }
        return nil
    }

    @discardableResult func reload(_ id: UUID, target: HtmlReloadTarget, store: AppStore) -> HtmlOverlayCommandFailure? {
        guard let slot = store.htmlOverlaySlot(id) else { return .noOverlay }
        return reload(sessionID: slot.session.id, pane: slot.pane, target: target, store: store)
    }

    @discardableResult func reloadPanel(in store: AppStore) -> HtmlOverlayCommandFailure? {
        if let failure = store.reloadSidebarPanel() { return failure }
        if let overlay = store.sidebarPanel?.overlay { pages[overlay.id]?.apply(overlay) }
        return nil
    }
}

extension AppStore {
    /// pageTaken hears the user put the keyboard in page `id`, which ends a pane switch still settling in its window.
    /// Focus the app restores by itself never comes here, or it would take the keys from a question.
    func pageTaken(_ id: UUID) {
        guard let slot = htmlOverlaySlot(id) else { return }
        GhosttySurfaceView.actions?.supersedePaneFocus(for: slot.session)
        // mirrors deferMouseToAsk: a session-wide page beside a shown pane ask selects the uncovered pane, or the
        // next refocus hands the keys back to the ask
        guard slot.pane == nil, let target = slot.session.askTargetPane, slot.session.askCovers(target) else { return }
        slot.session.splitFocused = target == .left
    }
}

extension HtmlOverlayPage {
    /// wire gives the page what only the Mac's store and AppKit view provide.
    func wire(to store: AppStore) {
        let id = id
        webView.setAccessibilityIdentifier("htmlOverlay.page")
        if overlay.acceptFiles, bridged {
            webView.fileDrop = HtmlOverlayFileDrop(pageID: id, store: store, viaOrigin: replica != nil)
            if overlay.javascript { webView.fileDrop?.install(on: webView.configuration.userContentController) }
        }
        if replica == nil, overlay.supportsPageCallsAndEvents {
            calls = HtmlPageCalls(page: self, slot: { [weak store] in store?.htmlOverlaySlot(id) },
                                  emit: { [weak store, instanceID] in store?.emitPageEvent($0, from: id, instance: instanceID, in: $1) })
        }
        webView.leavesFileDrops = overlay.fileDrops
        webView.onFocus = { [weak store] in
            guard let slot = store?.htmlOverlaySlot(id), let pane = slot.pane else { return }
            slot.session.splitFocused = pane == .right
        }
        webView.loadFailed = { [weak store] in store?.htmlOverlay(withID: id)?.loadState == .failed }
        webView.awaitsFirstContent = { [weak store] in store?.htmlOverlay(withID: id)?.awaitsFirstContent == true }
        webView.onClick = { [weak store] in store?.pageTaken(id) }
        webView.takesCtrlTab = !overlay.ctrlTab ? nil : { [weak store] in store?.takesCtrlTab(id) == true }
        webView.takesKeysFirst = !overlay.pageKeysFirst ? nil : { [weak store] in store?.takesKeysFirst(id) == true }
        // a split collapse or pane move takes the view out of its window with no visibility update
        webView.onDetach = { [weak self] in self?.endPrompt() }
        // an unhandled Esc returns only after the web process replies, so the page must still hold the keyboard then
        webView.onCancel = overlay.escapeAction == nil && reviewPage == nil ? nil : { [weak store, weak webView, weak reviewPage] in
            guard let webView, webView.window?.firstResponder === webView,
                  !GhosttySurfaceView.paletteOwnsFocus(in: webView.window) else { return }
            if let reviewPage { reviewPage.stepBack() } else { store?.escapeHtmlOverlay(id) }
        }
        reviewPage?.taken = { [weak store] in store?.pageTaken(id) }
        if let reviewPage, let review = overlay.source.reviewID {
            reviewPage.end = { [weak store] exit, done in done(store?.closeReview(review, exit)) }
        }
        webView.onUserInput = { [weak self, weak store] in
            self?.promptsSilenced = false
            store?.noteUserActivity()
        }
        dispatchLocal = { [weak store] data, reply in
            guard let store, let slot = store.htmlOverlaySlot(id) else { return reply(nil, "page closed") }
            let origin = HtmlBridgePage(window: HtmlOverlayRegistry.shared.windowID?(store), session: slot.session.id, pane: slot.pane)
            Self.send(HtmlBridge.request(from: data, page: origin), reply: reply)
        }
    }

    func wirePanel(to store: AppStore) {
        wire(to: store)
        let id = id
        webView.refusesFocus = true
        webView.suppressFocusRequests()
        refusesText = true
        calls = nil
        webView.onFocus = nil
        webView.onClick = nil
        webView.onCancel = nil
        dispatchLocal = { [weak store] data, reply in
            guard let store, store.sidebarPanel?.overlay.id == id else { return reply(nil, "page closed") }
            let panel = HtmlBridgePanel(window: HtmlOverlayRegistry.shared.windowID?(store), session: store.selectedSessionID)
            Self.send(HtmlBridge.request(from: data, panel: panel), reply: reply)
        }
    }

    private static func send(_ built: Result<ControlRequest, HtmlBridgeError>,
                             reply: @escaping @MainActor (Any?, String?) -> Void) {
        let request: ControlRequest
        switch built {
        case .success(let made): request = made
        case .failure(let refusal): return reply(nil, refusal.message)
        }
        guard let dispatch = HtmlOverlayRegistry.shared.dispatch else { return reply(nil, "control is unavailable") }
        Task {
            let (value, error) = HtmlOverlayBridge.reply(await dispatch(request))
            reply(value, error)
        }
    }

    func unwire() {
        webView.fileDrop?.close()
        calls?.documentChanged()
        webView.onFocus = nil
        webView.loadFailed = nil
        webView.awaitsFirstContent = nil
        webView.onClick = nil
        webView.onUserInput = nil
        webView.onDetach = nil
    }
}

extension AppStore: HtmlPageSink {
    func pageShown(_ id: UUID) -> Bool { htmlOverlaySlot(id) != nil || sidebarPanel?.overlay.id == id }

    // a page row closes through its session close, which its window's picker can refuse; any other page closes only its
    // overlay. A page with no slot sits in an undoable close and closes at its next mount.
    func closePageOnRequest(_ id: UUID) -> Bool {
        if sidebarPanel?.overlay.id == id { return closeSidebarPanel() }
        guard let close = HtmlOverlayRegistry.shared.closePageSession else { return closeHtmlOverlay(id) }
        return closeHtmlOverlay(id, closeRow: { close(self, $0) })
    }
}

struct SystemHtmlSharing: HtmlSharing {
    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// SystemBrowser opens with the default web browser whatever the URL's type, so a file shows as a page rather
/// than going to the app its type maps to.
struct SystemBrowser: HtmlBrowser {
    func confirm(_ url: URL, over view: NSView, _ done: @escaping (Bool) -> Void) -> (() -> Void)? {
        guard let window = view.window, window.attachedSheet == nil else { return nil }
        let alert = NSAlert()
        alert.messageText = "Open \(HtmlSource.origin(of: url) ?? url.absoluteString) in your browser?"
        alert.informativeText = url.absoluteString
        // cancel first makes it the Return default, so typing meant for the page cannot approve a surprise prompt
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        alert.beginSheetModal(for: window) { done($0 == .alertSecondButtonReturn) }
        return { [weak window] in window?.endSheet(alert.window, returnCode: .abort) }
    }

    func open(_ url: URL) -> Bool {
        guard let web = URL(string: "https://example.com"), let app = NSWorkspace.shared.urlForApplication(toOpen: web) else {
            return false
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        return true
    }
}
