import Foundation
import WebKit
import agtermCore

/// HtmlOverlayPage is one page's web view and the delegates that keep the model in step with it: load
/// state, the page and title shown, history, and the navigation policy.
@MainActor
final class HtmlOverlayPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    /// Storage is the browser store a page is built on, or the reason it has none and loads nothing.
    enum Storage {
        case ready(WKWebsiteDataStore)
        case unavailable(String)
    }

    let id: UUID
    let instanceID = UUID()
    let webView: HtmlOverlayWebView
    let backgroundColor: String?
    private(set) var overlay: HtmlOverlay
    /// refusesText keeps text out of a sidebar panel's fields: a right-click on one opens no menu, so nothing
    /// offers Paste or AutoFill there. Set in `prepare`, before the scripts are installed.
    var refusesText = false
    private weak var sink: (any HtmlPageSink)?
    private var appliedRevision: Int
    private let browser: any HtmlBrowser
    private let sharing: any HtmlSharing
    private var prompt: UUID?
    private var dismissPrompt: (() -> Void)?
    // a declined prompt silences the page until real input reaches its view: script can click links in a
    // loop, but it cannot make native mouse or key events
    var promptsSilenced = false
    private var onScreen = true
    private var theme: HtmlOverlayTheme
    private static let themeWorld = WKContentWorld.world(name: "agterm-theme")
    // macOS appends AutoFill to an editable spot's menu after willOpenMenu, so the menu is stopped before it exists
    private static let textMenuGuardScript = """
        addEventListener('contextmenu', e => {
          const editable = n => n instanceof Element && (n.isContentEditable || n.matches('input, textarea'));
          if (e.composedPath().some(editable)) e.preventDefault();
        }, true);
        """
    private static let markdownWorld = WKContentWorld.world(name: "agterm-markdown")
    private var observations: [NSKeyValueObservation] = []
    // a main-frame load in flight, explicit or started by the page; it must end loaded or failed, so a
    // policy cancel of its redirect reports failed rather than leaving the page loading
    private var loadPending = false
    // a document this web content process still shows, which an interrupted load leaves in place
    private var committed = false
    private var replicaCanEmit = false
    // the address of the document a browsing page shows; nil until its first commit, when the page
    // reports its source instead
    private var shownURL: URL?
    // stays set while the session sits in an undoable close, where no slot is found to close, so a
    // restored page closes at its next mount; a page row's stays set while its window's picker refuses the
    // session close, and is spent once that close accepts it, confirmed or cancelled
    private var closeRequested = false
    // an image, markdown, text, document or pdf page reads its file off the main actor; a result is applied only while this still
    // counts the load that started it, so a close or a newer reload drops a slow read's late result
    var textLoad = 0
    // navigations show() started, with their load: an older navigation cannot change the current load state
    private var builtNavigations: [(navigation: WKNavigation, load: Int)] = []
    private(set) var textPage: TextPageBridge?
    private(set) var reviewPage: ReviewPageBridge?
    private let storageFailure: String?
    let replica: HtmlReplicaLink?
    let staged: StagedPageSource?
    #if os(macOS)
    /// calls is set in `prepare` for a page whose methods the control API can call; nil for every other page.
    var calls: HtmlPageCalls?
    #endif
    private let revision: HtmlReplicaRevision
    /// usesSavedStore is true for a page built on the saved browser store.
    let usesSavedStore: Bool
    /// dispatchLocal runs a request from a page this app opened itself; nil leaves control unavailable to it.
    var dispatchLocal: (@MainActor (Data, @escaping @MainActor (Any?, String?) -> Void) -> Void)?

    /// init builds and starts loading the page; `prepare` gives the app its platform wiring before the page's scripts
    /// are installed, since a file drop adds its own script to that set.
    init(overlay: HtmlOverlay, sink: any HtmlPageSink, backgroundColor: String?, theme: HtmlOverlayTheme,
         browser: any HtmlBrowser, sharing: any HtmlSharing, storage: Storage, replica: HtmlReplicaLink? = nil,
         prepare: (HtmlOverlayPage) -> Void = { _ in }) {
        id = overlay.id
        self.replica = replica
        staged = switch overlay.source.kind {
        case .image: StagedPageSource(pageID: overlay.id, segment: "image")
        case .pdf: StagedPageSource(pageID: overlay.id, segment: "pdf")
        default: nil
        }
        let revision = HtmlReplicaRevision()
        revision.value = overlay.reloadRevision
        self.revision = revision
        self.browser = browser
        self.sharing = sharing
        self.overlay = overlay
        self.sink = sink
        self.backgroundColor = backgroundColor
        appliedRevision = overlay.reloadRevision
        self.theme = theme
        let configuration = WKWebViewConfiguration()
        switch storage {
        case .ready(let dataStore):
            configuration.websiteDataStore = dataStore
            storageFailure = nil
            usesSavedStore = dataStore.isPersistent
        case .unavailable(let failure):
            configuration.websiteDataStore = .nonPersistent()
            storageFailure = failure
            usesSavedStore = false
        }
        // the page's own scripts only; the theme user script and app evaluation run either way
        configuration.defaultWebpagePreferences.allowsContentJavaScript = overlay.javascript
        if let staged {
            configuration.setURLSchemeHandler(HtmlPageSchemeHandler(pageID: overlay.id, source: staged.source), forURLScheme: HtmlPageSchemeHandler.scheme)
        } else if case .replica = overlay.source, let replica {
            var source: HtmlPageSchemeHandler.Source = { path in try await replica.fetch(path, revision) }
            if overlay.markdownLinks != nil { source = MarkdownPageSource.replicaLinkSource(replica, revision: revision) }
            configuration.setURLSchemeHandler(HtmlPageSchemeHandler(pageID: overlay.id, source: source), forURLScheme: HtmlPageSchemeHandler.scheme)
        } else if case .markdown = overlay.source, let grant = overlay.markdownLinks {
            let handler = HtmlPageSchemeHandler(pageID: overlay.id, source: MarkdownPageSource.linkSource(grant))
            configuration.setURLSchemeHandler(handler, forURLScheme: HtmlPageSchemeHandler.scheme)
        }
        webView = HtmlOverlayWebView(frame: .zero, configuration: configuration)
        webView.pageID = overlay.id
        // a Force Click preview loads a link without the browser prompt a file from terminal output must go through
        webView.allowsLinkPreview = [.file, .url].contains(overlay.source.kind)
        // WKWebView has no public switch for a transparent canvas; this key lets an unstyled page show the
        // themed panel behind it while authored backgrounds still paint. A URL page takes the browser's
        // opaque canvas back once it has drawn, since a web app styled against it would lose its background here.
        if Self.styled(overlay.source, linked: replica != nil) || overlay.source.kind == .image {
            #if os(macOS)
            webView.setValue(false, forKey: "drawsBackground")
            #else
            webView.isOpaque = false
            #endif
        }
        #if os(macOS)
        if overlay.source.kind == .url {
            webView.setValue(false, forKey: "drawsBackground")
            configuration.userContentController.add(HtmlDrawnHandler(), contentWorld: Self.themeWorld, name: HtmlDrawnHandler.name)
        }
        #endif
        super.init()
        reviewPage = overlay.source.reviewID.map { review in
            let host = ReviewPageBridge.Host(load: { [weak self] in self?.showShell($0) }, fail: { [weak self] in self?.fail($0) },
                                             openLink: { [weak self] in self?.askToOpen($0) })
            return ReviewPageBridge(review, on: overlay.id, replica: replica?.review, webView: webView, sink: sink, host: host)
        }
        reviewPage?.strip.accent = ReviewPageBridge.accent(theme)
        prepare(self)
        installScripts()
        applyPdfAppearance()
        if bridged {
            let handler = HtmlOverlayBridgeHandler()
            handler.page = self
            let controller = webView.configuration.userContentController
            controller.addScriptMessageHandler(handler, contentWorld: HtmlOverlayBridge.world, name: HtmlOverlayBridge.handlerName)
            if overlay.javascript {
                controller.addScriptMessageHandler(handler, contentWorld: .page, name: HtmlOverlayBridge.handlerName)
                #if os(macOS)
                if let calls { controller.addScriptMessageHandler(calls, contentWorld: .page, name: HtmlPageCalls.handlerName) }
                #endif
            }
        }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        observations = [
            webView.observe(\.title) { [weak self] _, _ in Task { @MainActor in self?.reportPage() } },
            webView.observe(\.url) { [weak self] _, _ in Task { @MainActor in self?.urlChanged() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in Task { @MainActor in self?.reportPage() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in Task { @MainActor in self?.reportPage() } },
        ]
        textPage = textReads().flatMap {
            TextPageBridge(for: overlay, reads: $0, webView: webView, sink: sink, world: Self.markdownWorld) { [weak self] in self?.fail($0) }
        }
        loadOriginal()
    }

    /// applyTheme gives later loads a changed theme. A review wears it in place. A file page reloads what it shows,
    /// unless only the sidebar's color changed; a URL page gets the variables alone, at its next load. Nothing runs in
    /// an authored document: script the app evaluates there carries a user gesture that the page's own code can borrow.
    func applyTheme(_ theme: HtmlOverlayTheme) {
        guard theme != self.theme else { return }
        let reloads = !theme.hasSameTerminalColors(as: self.theme)
        self.theme = theme
        installScripts()
        if let reviewPage { return reviewPage.wear(theme) }
        guard reloads else { return }
        applyPdfAppearance()
        if let textPage { return textPage.loadDocument(fresh: false) }
        if styled { reloadShown() }
    }

    // WebKit's pdf view paints its margin from the view's appearance, never from page CSS, and repaints when it
    // changes; the pages stay the author's paper
    private func applyPdfAppearance() {
        guard overlay.source.kind == .pdf else { return }
        #if os(macOS)
        webView.appearance = NSAppearance(named: theme.dark ? .darkAqua : .aqua)
        #else
        webView.overrideUserInterfaceStyle = theme.dark ? .dark : .light
        #endif
    }

    // one set, because removing user scripts removes them all: the theme, the markdown or text renderer, and on a file
    // page the bridge adapter
    func installScripts() {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: theme.script(themed: styled), injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: Self.themeWorld))
        if refusesText {
            controller.addUserScript(WKUserScript(source: Self.textMenuGuardScript, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: Self.themeWorld))
        }
        #if os(macOS)
        controller.addUserScript(WKUserScript(source: Self.compositionScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: Self.insertWorld))
        if overlay.pageKeysFirst {
            controller.addUserScript(WKUserScript(source: PageKey.compositionScript, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: PageKey.world))
        }
        if overlay.source.kind == .url {
            controller.addUserScript(WKUserScript(source: HtmlDrawnHandler.script, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: Self.themeWorld))
        }
        #endif
        #if os(iOS)
        // the phone takes no files into a page, and before iOS 18.4 WebKit offers no open panel to refuse
        controller.addUserScript(WKUserScript(source: HtmlPhonePage.fileGuardScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: Self.themeWorld))
        if refusesText {
            controller.addUserScript(WKUserScript(source: HtmlPhonePage.textGuardScript, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: Self.themeWorld))
        }
        if HtmlPhonePage.authoredDocument(overlay.source) {
            controller.addUserScript(WKUserScript(source: HtmlPhonePage.viewportScript, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: Self.themeWorld))
        }
        #endif
        guard styled else { return }
        #if os(macOS)
        webView.underPageBackgroundColor = NSColor(agtermHex: theme.background)
        #else
        webView.underPageBackgroundColor = UIColor(agtermHex: theme.background)
        #endif
        if overlay.source.kind == .markdown {
            controller.addUserScript(WKUserScript(source: MarkdownAssets.shared.script, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: Self.markdownWorld))
        }
        if overlay.source.kind == .text {
            controller.addUserScript(WKUserScript(source: MarkdownAssets.shared.textScript, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: Self.markdownWorld))
        }
        if reviewPage != nil {
            controller.addUserScript(WKUserScript(source: MarkdownAssets.shared.reviewScript, injectionTime: .atDocumentEnd,
                                                  forMainFrameOnly: true, in: ReviewPageBridge.world))
        }
        guard bridged else { return }
        controller.addUserScript(WKUserScript(source: HtmlOverlayBridge.adapterScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: HtmlOverlayBridge.world))
        if overlay.javascript {
            var members = replica != nil && !refusesText ? HtmlOverlayBridge.replicaMembers : "{}"
            #if os(macOS)
            if calls != nil { members = HtmlPageCalls.members }
            #endif
            let helper = HtmlOverlayBridge.helperScript(adding: members)
            controller.addUserScript(WKUserScript(source: helper, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: .page))
            #if os(macOS)
            if let fileDrop = webView.fileDrop { controller.addUserScript(fileDrop.userScript) }
            #endif
        }
    }

    /// handleBridgeRequest runs one request the page sent and answers it through `reply` exactly once.
    /// The page is resolved where it sits NOW, so a request after a swap or a move acts from its new place, and a
    /// page that left its slot is refused before anything runs.
    func handleBridgeRequest(_ body: Any, mainFrame: Bool, reply: @escaping @MainActor (Any?, String?) -> Void) {
        guard mainFrame else { return reply(nil, "requests from frames are refused") }
        guard sink?.pageShown(id) == true else { return reply(nil, "page closed") }
        if (body as? [String: Any])?["cmd"] as? String == "page.emit", !replicaCanEmit {
            return reply(nil, "page unavailable")
        }
        guard JSONSerialization.isValidJSONObject(body), let data = try? JSONSerialization.data(withJSONObject: body) else {
            return reply(nil, "invalid request")
        }
        // a page shown for another Mac acts there, so its request goes as sent and that Mac fills the defaults
        if let replica, !(replica.ownPageCommandsLocal && Self.addressesOwnPage(body)) {
            let bridge = replica.bridge
            Task {
                do {
                    let (value, error) = HtmlOverlayBridge.reply(raw: try await bridge(data))
                    reply(value, error)
                } catch {
                    reply(nil, error.localizedDescription)
                }
            }
            return
        }
        guard let dispatchLocal else { return reply(nil, "control is unavailable") }
        dispatchLocal(data, reply)
    }

    /// addressesOwnPage is a reload or navigation that names no target, batch or window, which the page means for
    /// itself; an explicit null counts as absent, as the bridge reads it.
    static func addressesOwnPage(_ body: Any) -> Bool {
        guard let request = body as? [String: Any], let command = request["cmd"] as? String,
              ["session.overlay.reload", "session.overlay.navigate"].contains(command) else { return false }
        let args = request["args"] as? [String: Any]
        let named = [request["target"], args?["targets"], args?["window"]].contains { $0 != nil && !($0 is NSNull) }
        return !named
    }

    private var styled: Bool { Self.styled(overlay.source, linked: replica != nil) }
    var bridged: Bool { Self.bridged(overlay.source, linked: replica != nil) }

    private static func styled(_ source: HtmlSource, linked: Bool) -> Bool {
        [.markdown, .text, .document, .review].contains(source.kind) || bridged(source, linked: linked)
    }

    // only a page its author wrote drives the control API; a markdown, text or clicked HTML file comes from untrusted output
    private static func bridged(_ source: HtmlSource, linked: Bool) -> Bool {
        switch source {
        case .file: return true
        case .replica(_, .html): return linked
        case .replica: return false
        case .url, .image, .markdown, .text, .document, .pdf, .files, .unreadable, .review: return false
        }
    }

    /// apply takes the model's latest value and reloads when its revision moved. It also finishes a close
    /// the page asked for while its session was hidden.
    func apply(_ overlay: HtmlOverlay) {
        self.overlay = overlay
        textPage?.apply(overlay)
        closeIfRequested()
        guard overlay.reloadRevision != appliedRevision else { return }
        replicaCanEmit = false
        appliedRevision = overlay.reloadRevision
        revision.value = overlay.reloadRevision
        if overlay.reloadTarget == .current { reloadShown() } else { loadOriginal() }
    }

    private func reloadShown() {
        // before a first commit WebKit has nothing to reload, so the source is loaded again instead
        if !textLoaded, committed {
            loadPending = true
            webView.reload()
        } else {
            loadOriginal()
        }
    }

    func navigate(_ navigation: HtmlNavigation) -> String? {
        switch navigation {
        case .back:
            guard webView.canGoBack else { return OverlayHtmlError.noHistory(.back) }
            webView.goBack()
        case .forward:
            guard webView.canGoForward else { return OverlayHtmlError.noHistory(.forward) }
            webView.goForward()
        case .browser:
            if case .replica = overlay.source { return OverlayHtmlError.remoteFile }
            if case .markdown = overlay.source { return OverlayHtmlError.markdownInOverlay }
            if case .text = overlay.source { return OverlayHtmlError.textInOverlay }
            if case .document = overlay.source { return OverlayHtmlError.documentInOverlay }
            if case .pdf = overlay.source { return OverlayHtmlError.pdfInOverlay }
            guard let url = browserURL else { return OverlayHtmlError.unreadablePage }
            guard browser.open(url) else { return OverlayHtmlError.noBrowser }
        case .finder:
            if case .replica = overlay.source { return OverlayHtmlError.remoteFile }
            guard case .file = overlay.source, let url = pageURL else { return OverlayHtmlError.finderRequiresFile }
            sharing.reveal(url)
        }
        return nil
    }

    func copyLink() {
        guard let url = browserURL else { return }
        sharing.copy(url.absoluteString)
    }

    /// focusSearch moves the keyboard into a text page's search field, a replica's included.
    func focusSearch() {
        #if os(macOS)
        webView.window?.makeFirstResponder(webView)
        #endif
        webView.callAsyncJavaScript("agtermTextFocusSearch()", arguments: [:], in: nil, in: Self.markdownWorld)
    }

    /// setOnScreen takes whether the page is shown; a page out of sight asks nothing, and its pending prompt
    /// goes with it.
    func setOnScreen(_ onScreen: Bool) {
        self.onScreen = onScreen
        textPage?.onScreen = onScreen
        if !onScreen { endPrompt() }
    }

    func close() {
        #if os(macOS)
        unwire()
        #endif
        textLoad += 1
        staged?.clear()
        builtNavigations.removeAll()
        textPage?.stop()
        endPrompt()
        // a review's handler stays until the last of what the user did is in
        if let reviewPage { reviewPage.close() } else { webView.configuration.userContentController.removeAllScriptMessageHandlers() }
        observations.removeAll()
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    // a file page without a grant and an image, text or document page, or a markdown page without a link grant, are
    // loaded from text: they sit at about:blank and cannot navigate, so the file they came from is both the current
    // page and what the user is looking at; a pdf page shows only its staged bytes, so it reloads from its file too
    private var textLoaded: Bool {
        switch overlay.source {
        case .file(_, nil), .image, .text, .document, .pdf, .review: return true
        case .markdown: return overlay.markdownLinks == nil
        case .replica(_, let content): return content != .html && overlay.markdownLinks == nil
        default: return false
        }
    }

    private func loadOriginal() {
        if let storageFailure { return fail(storageFailure) }
        loadPending = true
        switch overlay.source {
        case .url(let url):
            webView.load(URLRequest(url: url))
        case .file(let path, let grantRoot?):
            webView.loadFileURL(URL(fileURLWithPath: path), allowingReadAccessTo: URL(fileURLWithPath: grantRoot))
        case .file(let path, nil):
            textLoad += 1
            do {
                let html = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
                if let navigation = webView.loadHTMLString(html, baseURL: nil) { builtNavigations.append((navigation, textLoad)) }
            } catch {
                fail(error.localizedDescription)
            }
        case .replica(let path, let content) where content == .html || overlay.markdownLinks != nil:
            guard replica != nil, let url = HtmlPageSchemeHandler.url(pageID: id, path: overlay.markdownLinks?.path ?? path) else {
                return fail(OverlayHtmlError.remoteFile)
            }
            webView.load(URLRequest(url: url))
        case .replica(_, .text) where textPage != nil:
            textPage?.loadDocument(fresh: true)
        case .replica(let path, .image):
            guard replica != nil else { return fail(OverlayHtmlError.remoteFile) }
            loadImage { [weak self] in await self?.replicaImage(path) ?? .failure(ReplicaContentFailure(message: OverlayHtmlError.remoteFile)) }
        case .replica(let path, .pdf):
            guard replica != nil else { return fail(OverlayHtmlError.remoteFile) }
            loadPdf { [weak self] in await self?.replicaPdf(path) ?? .failure(ReplicaContentFailure(message: OverlayHtmlError.remoteFile)) }
        case .replica(let path, let content):
            guard replica != nil else { return fail(OverlayHtmlError.remoteFile) }
            textLoad += 1
            let load = textLoad
            Task { @MainActor [weak self] in
                guard let page = await self?.replicaContentPage(path: path, content: content), let self, textLoad == load else { return }
                switch page {
                case .failure(let failure): fail(failure.message)
                case .success(let html): await show(html, load: load)
                }
            }
        case .image(let path):
            loadImage {
                await Task.detached(priority: .userInitiated) {
                    ImageProbe.load(path: path).map { probe, data in (probe.mimeType, data) }.mapError { ReplicaContentFailure(message: $0.description) }
                }.value
            }
        case .markdown(let path):
            if let grant = overlay.markdownLinks, let url = HtmlPageSchemeHandler.url(pageID: id, path: grant.path) {
                webView.load(URLRequest(url: url))
                return
            }
            let style = MarkdownAssets.shared.style
            loadBuilt { MarkdownProbe.load(path: path).map { MarkdownPage.html(markdown: $0.markdown, images: $0.images, style: style) } }
        case .text:
            textPage?.loadDocument(fresh: true)
        case .document(let path): loadBuilt { DocumentProbe.load(path: path) }
        case .pdf(let path):
            loadPdf {
                await Task.detached(priority: .userInitiated) {
                    PdfPage.read(path: path).mapError { ReplicaContentFailure(message: $0.description) }
                }.value
            }
        case .unreadable(let reason): fail(reason)
        case .review: reviewPage?.load()
        case .files: break
        }
    }

    private func loadBuilt<Failure: Error & CustomStringConvertible>(_ build: @escaping @Sendable () -> Result<String, Failure>) {
        textLoad += 1
        let load = textLoad
        Task { @MainActor [weak self] in
            let page = await Task.detached(priority: .userInitiated) { build() }.value
            guard let self, textLoad == load else { return }
            switch page {
            case .failure(let failure): fail(failure.description)
            case .success(let html): await show(html, load: load)
            }
        }
    }

    private func showShell(_ html: String) {
        textLoad += 1
        let load = textLoad
        Task { await show(html, load: load) }
    }

    func show(_ html: String, load: Int) async {
        await show(load: load) { $0.loadHTMLString(html, baseURL: nil) }
    }

    func show(load: Int, _ start: (WKWebView) -> WKNavigation?) async {
        let filtered = [.document, .pdf, .review].contains(overlay.source.kind)
            ? await DocumentRules.shared.install(on: webView.configuration.userContentController) : true
        guard textLoad == load else { return }
        guard filtered else { return fail(DocumentRules.unavailable) }
        if let navigation = start(webView) { builtNavigations.append((navigation, load)) }
    }

    private func isStale(_ navigation: WKNavigation?) -> Bool {
        builtNavigations.first { $0.navigation === navigation }.map { $0.load != textLoad } ?? false
    }

    // drops a navigation that ended from the record and says whether a newer load overtook it
    private func endedStale(_ navigation: WKNavigation?) -> Bool {
        let stale = isStale(navigation)
        builtNavigations.removeAll { $0.navigation === navigation }
        return stale
    }

    typealias ReplicaContentFailure = HtmlReplicaLink.ReadFailure

    // the origin already judged these files, but the bytes are judged again here as a local file's would be, since
    // a file can change between the origin's check and this fetch
    private func replicaContentPage(path: String, content: ReplicaContent) async -> Result<String, ReplicaContentFailure> {
        switch content {
        // an html page, a picture and a pdf load through the scheme handler, a text page through its bridge
        case .html, .text, .image, .pdf:
            return .failure(ReplicaContentFailure(message: OverlayHtmlError.remoteFile))
        case .markdown:
            let fetched = await fetchReplica(path, limit: MarkdownPage.maxBytes,
                                             local: (MarkdownFile.Failure.tooLarge(path).description, MarkdownFile.Failure.unreadable(path).description))
            guard case .success(let data) = fetched else { return fetched.map { _ in "" } }
            let fetch: @Sendable (String, Int) async -> Data? = { [weak self] path, limit in
                try? await self?.fetchReplica(path, limit: limit, local: ("", "")).get()
            }
            return await MarkdownPageSource.replica(markdown: data, path: path, root: overlay.folder, fetch: fetch)
                .mapError { ReplicaContentFailure(message: $0.description) }
        case .document:
            let fetched = await fetchReplica(path, limit: DocumentPage.maxBytes, local: (DocumentProbe.Failure.tooLarge(path).description, DocumentProbe.Failure.unreadable(path).description))
            guard case .success(let data) = fetched else { return fetched.map { _ in "" } }
            return await Task.detached(priority: .userInitiated) { DocumentProbe.html(data, path: path).mapError { ReplicaContentFailure(message: $0.description) } }.value
        }
    }

    private func textReads() -> TextPageReads? {
        switch overlay.source {
        case .text(let path, _): .local(path)
        case .replica(let path, .text): replica.map { .replica(path, link: $0, revision: revision) }
        default: nil
        }
    }

    func fetchReplica(_ path: String, limit: Int,
                      local: (tooLarge: String, unreadable: String)) async -> Result<Data, ReplicaContentFailure> {
        guard let replica else { return .failure(ReplicaContentFailure(message: local.unreadable)) }
        return await replica.read(path, revision: revision, limit: limit, local: local)
    }

    // a file page opens its own file, never one it navigated to; a URL page opens what it shows, which its
    // policy keeps to HTTP(S); an unreadable page has neither
    private var browserURL: URL? {
        switch overlay.source {
        case .files, .unreadable, .review: return nil
        case .file(let path, _), .replica(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path):
            return URL(fileURLWithPath: path)
        case .url(let original):
            let shown = overlay.browse ? shownURL : webView.url
            guard let url = shown, url.scheme == "http" || url.scheme == "https" else { return original }
            return url
        }
    }

    // a page's own hand-off asks first, one prompt at a time; a request while one is up is dropped
    private func askToOpen(_ url: URL) {
        guard onScreen, prompt == nil, !promptsSilenced else { return }
        let token = UUID()
        prompt = token
        let dismiss = browser.confirm(url, over: webView) { [weak self] approved in self?.answer(token, url, approved) }
        guard prompt == token else { return }
        guard let dismiss else {
            prompt = nil
            return
        }
        dismissPrompt = dismiss
    }

    private func answer(_ token: UUID, _ url: URL, _ approved: Bool) {
        guard prompt == token else { return }
        prompt = nil
        dismissPrompt = nil
        if approved {
            _ = browser.open(url)
        } else {
            promptsSilenced = true
        }
    }

    func endPrompt() {
        let dismiss = dismissPrompt
        prompt = nil
        dismissPrompt = nil
        dismiss?()
    }

    // `webView.url` names a pending load before its document replaces the one shown, so a browsing page
    // takes its address at commit. A change on the shown origin is taken at once: it cannot change the
    // site named, and a fragment or pushState change has no commit to wait for
    private func urlChanged() {
        // a link page's pending load names a file not read yet, which may never load
        if let url = webView.url, let shownURL, HtmlSource.origin(of: url) == HtmlSource.origin(of: shownURL),
           overlay.markdownLinks == nil || url.path == shownURL.path {
            self.shownURL = url
        }
        reportPage()
    }

    private var pageURL: URL? {
        if overlay.browse, case .url(let source) = overlay.source { return shownURL ?? source }
        if textLoaded, case .file(let path, _) = overlay.source { return URL(fileURLWithPath: path) }
        // a pdf page's scheme address names its staged load, never the file
        if case .pdf(let path) = overlay.source { return URL(fileURLWithPath: path) }
        if case .replica(let path, .pdf) = overlay.source { return URL(fileURLWithPath: path) }
        if overlay.markdownLinks != nil, let shownURL { return URL(fileURLWithPath: shownURL.path) }
        // a replica's scheme address names this Mac's page id; what it shows is that path on the other Mac
        if let url = webView.url, url.scheme == HtmlSource.replicaScheme { return URL(fileURLWithPath: url.path) }
        if let url = webView.url, url.scheme != "about" { return url }
        switch overlay.source {
        case .file(let path, _), .replica(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path):
            return URL(fileURLWithPath: path)
        case .url(let url): return url
        case .files, .unreadable, .review: return nil
        }
    }

    private func reportPage() {
        guard webView.url != nil, let url = pageURL else { return }
        let title = webView.title.flatMap { $0.isEmpty ? nil : $0 }
        sink?.setHtmlPage(id, HtmlPageInfo(page: url.isFileURL ? url.path : url.absoluteString, title: title,
                                            canGoBack: webView.canGoBack, canGoForward: webView.canGoForward))
    }

    func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if let reviewPage { return reviewPage.admits(action) ? .allow : .cancel }
        guard let url = action.request.url else { return .cancel }
        let target: HtmlNavigationTarget = action.targetFrame.map { $0.isMainFrame ? .mainFrame : .subframe } ?? .newWindow
        let userActivated = action.navigationType == .linkActivated
        let decision = HtmlNavigationPolicy.decide(HtmlNavigationAction(url: url, target: target, userActivated: userActivated),
                                                   overlay: overlay)
        if decision == .openExternal { askToOpen(url) }
        if decision == .cancel, target == .mainFrame, !userActivated, loadPending {
            fail("navigation blocked: \(url.absoluteString)")
        }
        return decision == .allow ? .allow : .cancel
    }

    func webView(_: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard !isStale(navigation) else { return }
        #if os(macOS)
        calls?.loadStarted()
        #endif
        replicaCanEmit = false
        loadPending = true
        sink?.setHtmlLoadState(id, state: .loading, error: nil)
    }

    func webView(_: WKWebView, didCommit _: WKNavigation!) {
        #if os(macOS)
        webView.fileDrop?.documentChanged()
        calls?.documentCommitted()
        #endif
        replicaCanEmit = replica != nil && overlay.javascript
        committed = true
        shownURL = webView.url
        reportPage()
    }

    func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        guard !endedStale(navigation) else { return }
        loadPending = false
        sink?.setHtmlLoadState(id, state: .loaded, error: nil)
        reportPage()
    }

    func webView(_: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !endedStale(navigation) else { return }
        reportFailure(error)
    }

    func webView(_: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !endedStale(navigation) else { return }
        reportFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        #if os(macOS)
        webView.fileDrop?.documentChanged()
        calls?.documentChanged()
        #endif
        builtNavigations.removeAll()
        committed = false
        shownURL = nil
        if reviewPage?.processEnded() == true { return }
        fail("web content process terminated")
    }

    // a navigation this policy cancelled, or one superseded by the next, is not a failed page: the policy
    // reports its own cancel of a pending load, and the superseding load has its own outcome
    private func reportFailure(_ error: Error) {
        let nsError = error as NSError
        // a cancel with nothing loading after it is the page's own window.stop(). A reload, or a page replacing its own
        // navigation, also reads so until its start, which WebKit reports right after this and which sets `loading` again
        let cancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        if cancelled, webView.isLoading { return }
        // "Frame load interrupted", 102 in the legacy WebKit domain: a policy cancel this page already reported,
        // a clicked link's redirect handed to the browser, or WebKit dropping a response it cannot show; each
        // leaves any document already shown in place
        // a link page also keeps its document when a followed link cannot be read
        if cancelled || nsError.domain == "WebKitErrorDomain" && nsError.code == 102 || overlay.markdownLinks != nil {
            guard loadPending else { return }
            guard committed else { return fail(nsError.localizedDescription) }
            replicaCanEmit = replica != nil && overlay.javascript
            loadPending = false
            sink?.setHtmlLoadState(id, state: .loaded, error: nil)
            reportPage()
            return
        }
        fail(nsError.localizedDescription)
    }

    func fail(_ message: String) {
        replicaCanEmit = false
        loadPending = false
        staged?.clear()
        reviewPage?.loadFailed()
        sink?.setHtmlLoadState(id, state: .failed, error: message)
    }

    func webView(_: WKWebView, createWebViewWith _: WKWebViewConfiguration, for _: WKNavigationAction,
                 windowFeatures _: WKWindowFeatures) -> WKWebView? { nil }

    /// webViewDidClose closes the overlay of a page whose `window.close()` WebKit accepted, as the panel's
    /// close button does: a page row through its session close, any other page by closing only its overlay.
    func webViewDidClose(_: WKWebView) {
        closeRequested = true
        closeIfRequested()
    }

    /// retryClose asks again for a close this page kept while its window's picker blocked it.
    func retryClose(in sink: any HtmlPageSink) {
        guard self.sink === sink else { return }
        closeIfRequested()
    }

    // deferred because the close releases this page, clearing the delegate WebKit is calling through
    private func closeIfRequested() {
        guard closeRequested else { return }
        Task { [weak self] in
            guard let self, closeRequested, let sink else { return }
            // cleared across the hand-off: a page row's confirmation runs a nested event loop, where `apply` or a retry
            // would otherwise ask a second time
            closeRequested = false
            closeRequested = !sink.closePageOnRequest(id)
        }
    }

    func webView(_: WKWebView, runJavaScriptAlertPanelWithMessage _: String, initiatedByFrame _: WKFrameInfo) async {}

    func webView(_: WKWebView, runJavaScriptConfirmPanelWithMessage _: String,
                 initiatedByFrame _: WKFrameInfo) async -> Bool { false }

    func webView(_: WKWebView, runJavaScriptTextInputPanelWithPrompt _: String, defaultText _: String?,
                 initiatedByFrame _: WKFrameInfo) async -> String? { nil }

    #if os(macOS)
    func webView(_: WKWebView, runOpenPanelWith _: WKOpenPanelParameters,
                 initiatedByFrame _: WKFrameInfo) async -> [URL]? { nil }
    #else
    @available(iOS 18.4, *)
    func webView(_: WKWebView, runOpenPanelWith _: WKOpenPanelParameters,
                 initiatedByFrame _: WKFrameInfo) async -> [URL]? { nil }
    #endif

    func webView(_: WKWebView, decideMediaCapturePermissionsFor _: WKSecurityOrigin, initiatedBy _: WKFrameInfo,
                 type _: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

@MainActor
protocol HtmlSharing {
    func reveal(_ url: URL)
    func copy(_ text: String)
}

/// HtmlBrowser hands a page's URLs to the user's web browser. `confirm` puts a nonblocking prompt over the page,
/// calls `done` once with the answer, and returns what dismisses it, or nil when it could show nothing.
@MainActor
protocol HtmlBrowser {
    #if os(macOS)
    func confirm(_ url: URL, over view: NSView, _ done: @escaping (Bool) -> Void) -> (() -> Void)?
    #else
    func confirm(_ url: URL, over webView: WKWebView, _ done: @escaping (Bool) -> Void) -> (() -> Void)?
    #endif
    func open(_ url: URL) -> Bool
}

#if os(iOS)
/// HtmlOverlayWebView is the phone's page view; the Mac's adds focus, keys and file drops.
final class HtmlOverlayWebView: WKWebView {
    var pageID: UUID?
}
#endif

#if os(macOS)
/// HtmlDrawnHandler gives a URL page its opaque canvas after two frames. Commit and finish can both come before the
/// first paint, and a canvas turned opaque there flashes white over a dark theme.
@MainActor
private final class HtmlDrawnHandler: NSObject, WKScriptMessageHandler {
    static let name = "agtermDrawn"
    // asked again at load, since a page cancelling every pending frame callback as it starts cancels this one too
    static let script = """
        (() => {
          const report = () => requestAnimationFrame(() => requestAnimationFrame(() => webkit.messageHandlers.\(name).postMessage(null)));
          report();
          addEventListener('load', report);
        })();
        """

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        message.webView?.setValue(true, forKey: "drawsBackground")
    }
}
#endif
