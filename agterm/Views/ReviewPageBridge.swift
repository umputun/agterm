import Foundation
import Observation
import WebKit
import agtermCore

/// ReviewPageFolder is the page of a folder whose files a review's page draws, one at a time.
@MainActor
protocol ReviewPageFolder: AnyObject {
    /// reviewRead hears of the review once, before anything of it is on the page.
    func reviewRead(_ shown: ShownReview, _ model: ReviewModel)
    func canWrite(_ anchor: ReviewAnchor) -> Bool
    /// hidesNotes says whether the notes on a file wait for the text they were made on.
    func hidesNotes(of path: String?) -> Bool
    /// reviewChanged follows a change of the draft, the open editor or the page's own height.
    func reviewChanged()
    /// jump shows the file `target` is about, and the item there; `writes` opens its text.
    func jump(to target: ReviewModel.Target, writes: Bool)
}

/// ReviewPageBridge shows a review on the bundled page: it gives the page the reviewed text and every change of the
/// draft, and brings what the user does there to the review's rules. The page runs in a content world of its own, so
/// nothing a reviewed document holds can reach it.
@MainActor
final class ReviewPageBridge {
    /// Host is what the bridge needs from the web page it sits on.
    struct Host {
        /// load starts the empty page the scripts fill.
        let load: @MainActor (String) -> Void
        let fail: @MainActor (String) -> Void
        let openLink: @MainActor (URL) -> Void
        let selected: @MainActor (String) -> Void
    }

    /// Strip is what the app draws over the page.
    @MainActor
    @Observable
    final class Strip {
        var status = ReviewStatus()
        /// accent is the theme's color of its main button, as `#rrggbb`.
        var accent = ""
        /// height is what the bar takes, with the cards under it where the page shows them alone.
        var height = 0.0
        /// isOpen is whether a list or an editor needs the whole screen.
        var isOpen = false
    }

    static let world = WKContentWorld.world(name: "agterm-review")
    private static let handlerName = "agtermReview"
    static let unreadable = "The reviewed text cannot be read"

    let strip = Strip()
    private(set) var model: ReviewModel?
    /// taken runs when the user puts the keyboard in the page other than by a click on it, nil where nothing competes for it.
    var taken: (() -> Void)?
    /// end lets go of a review this machine keeps.
    var end: (@MainActor (ReviewExit, @escaping @MainActor (ReviewFailure?) -> Void) -> Void)?
    let replica: ReviewReplica?
    /// folder is set on the page of a folder review.
    weak var folder: (any ReviewPageFolder)?
    /// isMoving is true while another file is on its way to the page, when no note is opened on the one leaving it.
    var isMoving = false
    private let review: UUID
    private let pageID: UUID
    private let webView: WKWebView
    private let host: Host
    private weak var sink: (any HtmlPageSink)?
    private var source: ReviewSource?
    private(set) var page: ReviewPage?
    /// holdsWhole is whether `source` has the whole files of a diff.
    private var holdsWhole = true
    private var loads = 0
    /// isFilled is true while the page holds the text, so it can be given the draft.
    private(set) var isFilled = false { didSet { if isFilled { endWaits(true) } } }
    private var waits: [CheckedContinuation<Bool, Never>] = []
    /// hasFailed is true from a load that ended with nothing to show until the next one starts.
    private(set) var hasFailed = false
    private var shows = 0
    private var showing: Task<Bool, Never>?
    /// isShowing is true from the first time this page held the text until it starts over.
    private var isShowing = false
    private var isPushing = false
    private var isLayingOut = false
    /// framesLeft is how many documents the page may still put in its frame, which is the reviewed page once.
    private var framesLeft = 0
    /// widened are the places a diff was last laid out to show, so one that cannot be read again is tried once.
    private var widened: Set<ReviewAnchor> = []
    private var flushes = 0
    private var flushed = 0
    private var closed = false
    /// parting is the last hand-over, once the page closes or another screen has the review.
    private var parting: Task<String?, Never>?

    init(_ review: UUID, on overlay: UUID, replica: ReviewReplica?, webView: WKWebView, sink: any HtmlPageSink, host: Host) {
        self.review = review
        pageID = overlay
        self.replica = replica
        self.webView = webView
        self.sink = sink
        self.host = host
        let handler = Handler()
        handler.bridge = self
        webView.configuration.userContentController.add(handler, contentWorld: Self.world, name: Self.handlerName)
        replica?.saveScreen = { [weak self] in await self?.handOver() }
    }

    // MARK: Loading

    /// load reads the review, unless it is here already, and starts the page over with it.
    func load() {
        loads += 1
        (isFilled, isShowing, hasFailed) = (false, false, false)
        let load = loads
        Task {
            let found = await read()
            guard load == loads, !closed else { return }
            guard found else { return host.fail(Self.unreadable) }
            framesLeft = page?.model.review.kind == .html ? 1 : 0
            host.load(ReviewPageDocument.shell(style: MarkdownAssets.shared.reviewStyle))
        }
    }

    /// loadFailed hears of every failure of the page, its web view's own included.
    func loadFailed() {
        hasFailed = true
        endWaits(false)
    }

    private func endWaits(_ isReady: Bool) {
        let waits = waits
        self.waits = []
        for wait in waits { wait.resume(returning: isReady) }
    }

    /// ready waits until the page takes a text; false when it failed or closed.
    func ready() async -> Bool {
        if isFilled || closed || hasFailed { return isFilled && !closed }
        return await withCheckedContinuation { waits.append($0) }
    }

    // a review that cannot be read still has its notes, which can be sent or thrown away
    private func read() async -> Bool {
        if page != nil { return true }
        guard !closed else { return false }
        guard let shown = await ShownReview.read(review, replica: replica, for: self), !closed else { return false }
        if page != nil { return true }
        model?.close()
        let model = ReviewModel(shown.source.review, in: shown.holder)
        self.model = model
        model.onChange = { [weak self] in self?.changed() }
        model.onEnd = { [weak self] exit, done in
            guard let replica = self?.replica else { return self?.end?(exit, done) ?? () }
            Task { done(await replica.exit(exit)) }
        }
        model.onLeave = { [weak self] in self?.leave() }
        if replica == nil { ReviewRegistry.shared.setScreen(self, of: review) }
        folder?.reviewRead(shown, model)
        showStatus()
        sink?.setHtmlPage(pageID, HtmlPageInfo(page: shown.source.review.path, title: nil, canGoBack: false, canGoForward: false))
        guard shown.isReadable else { return false }
        (source, holdsWhole) = (shown.source, replica == nil)
        let document = await Self.document(shown.source, whole: false, around: ReviewPage.anchors(model))
        guard !closed, self.model === model else { return false }
        let page = ReviewPage(model, document: document, wholeFits: shown.wholeFits)
        page.canWrite = { [weak self] in self?.folder?.canWrite($0) != false }
        page.hides = { [weak self] in self?.folder?.hidesNotes(of: $0) == true }
        self.page = page
        return true
    }

    @concurrent
    private nonisolated static func document(_ source: ReviewSource, whole: Bool, around: Set<ReviewAnchor>, file: ReviewPageFile? = nil) async -> ReviewPageDocument {
        var source = source
        if case .patch(let patch) = source.content, !whole {
            let shown = patch.view(around: Array(around))
            source = ReviewSource(review: source.review, text: shown, content: .patch(ReviewPatch(shown)), pictures: source.pictures, fit: source.fit)
        }
        #if os(macOS)
        return ReviewPageDocument(source, strip: true, anchors: around, file: file)
        #else
        return ReviewPageDocument(source, strip: false, anchors: around, file: file)
        #endif
    }

    /// layOut shows a diff again with other lines around its changes, or with whole files.
    private func layOut() {
        guard let page, let model, !isLayingOut else { return }
        isLayingOut = true
        widened = page.anchors
        let whole = page.whole, around = widened
        Task {
            let isLaid = await layOut(page, model, whole: whole, around: around)
            isLayingOut = false
            // a note may have come meanwhile, on lines this layout leaves out too
            if isLaid { widen() }
        }
    }

    private func layOut(_ page: ReviewPage, _ model: ReviewModel, whole: Bool, around: Set<ReviewAnchor>) async -> Bool {
        if let replica, !holdsWhole {
            guard (try? await replica.loadText(whole: whole)) != nil, let read = replica.source else {
                page.whole = false
                model.report("The diff could not be read again")
                return false
            }
            (source, holdsWhole) = (read, whole)
        }
        guard let source else { return false }
        let document = await Self.document(source, whole: whole, around: around)
        guard !closed, self.page === page else { return false }
        if isFilled { await fill(document) } else { page.show(document) }
        return true
    }

    private func widen() {
        if let page, page.isNarrow, page.anchors != widened { layOut() }
    }

    // a tap still on its way names a row of the old layout, so `next` takes over only once the page has drawn it
    @discardableResult
    private func fill(_ next: ReviewPageDocument? = nil) async -> Bool {
        guard let page else { return false }
        let load = loads, document = next ?? page.document
        isFilled = false
        do {
            _ = try await run("await agtermReview.load(JSON.parse(content))", ["content": document.json])
        } catch {
            if load == loads, !closed { host.fail(error.localizedDescription) }
            return false
        }
        guard load == loads, !closed else { return false }
        page.show(document)
        (isFilled, isShowing) = (true, true)
        push()
        return true
    }

    /// show puts `file` of a folder on the page, `next` having its text; false when it did not get there. One file goes at
    /// a time and a later call wins. `isWanted` is asked right before, and `shown` runs with the page already on `file`.
    func show(_ next: ReviewSource, _ file: ReviewPageFile, isWanted: @escaping @MainActor () -> Bool = { true },
              shown: @escaping @MainActor () -> Void) async -> Bool {
        shows += 1
        let turn = shows, before = showing
        let task = Task {
            let document = await Self.document(next, whole: true, around: [], file: file)
            _ = await before?.value
            // a web process lost on the way starts the page over, which is then filled again
            while turn == shows, await ready(), turn == shows, isWanted() {
                guard await fill(document) else { continue }
                source = next
                shown()
                push()
                return true
            }
            return false
        }
        showing = task
        return await task.value
    }

    /// go makes an item of the shown file current.
    func go(to target: ReviewModel.Target, writes: Bool) { tell("agtermReview.show(key, writes)", ["key": ReviewPage.key(target), "writes": writes]) }

    /// admits says whether `action` may load: the empty page itself, and in its frame the reviewed page, once. A refresh, a
    /// link or a frame that page holds asks here too.
    func admits(_ action: WKNavigationAction) -> Bool {
        guard let frame = action.targetFrame else { return false }
        let address = action.request.url?.absoluteString
        if frame.isMainFrame { return address == "about:blank" }
        guard address == "about:srcdoc", framesLeft > 0 else { return false }
        framesLeft -= 1
        return true
    }

    /// processEnded starts a page over whose web process is gone; one that dies before it shows anything is failed.
    func processEnded() -> Bool {
        guard isShowing else { return false }
        load()
        return true
    }

    // MARK: To the page

    private func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: Self.world)
    }

    private func tell(_ script: String, _ arguments: [String: Any] = [:]) {
        guard isFilled else { return }
        Task { _ = try? await run(script, arguments) }
    }

    /// open runs a script that answers whether it put the keyboard in the page.
    private func open(_ script: String, _ arguments: [String: Any]) {
        guard isFilled else { return }
        Task { if try await run(script, arguments) as? Bool == true { taken?() } }
    }

    private func showStatus() {
        let height = page?.height ?? 0, isOpen = page?.isListing == true || model?.editor != nil
        if strip.height != height { strip.height = height }
        if strip.isOpen != isOpen { strip.isOpen = isOpen }
        guard let status = page?.status ?? model?.status, strip.status != status else { return }
        strip.status = status
    }

    private func changed() {
        showStatus()
        folder?.reviewChanged()
        widen()
        push()
    }

    /// push gives the page the draft as it is once this turn is over, so several changes draw once.
    private func push() {
        guard isFilled, !isPushing else { return }
        isPushing = true
        Task {
            isPushing = false
            guard isFilled, let page else { return }
            _ = try? await run("agtermReview.state(JSON.parse(state))", ["state": page.state(flushes: flushed)])
        }
    }

    static func accent(_ theme: HtmlOverlayTheme) -> String { theme.palette.count > 4 ? theme.palette[4] : "" }

    /// wear gives the page the colors of `theme`. Script is safe here, since no document of others shares the page's own.
    func wear(_ theme: HtmlOverlayTheme) {
        strip.accent = Self.accent(theme)
        tell("document.getElementById('agterm-theme').textContent = style; agtermReview.theme()", ["style": theme.stylesheet(themed: true)])
    }

    // MARK: From the page

    private func take(_ message: ReviewPageMessage) {
        if message.action == .ready {
            Task { await fill() }
            return
        }
        guard let page, parting == nil, !isMoving || message.action != .write else { return }
        perform(page.take(message))
        // what is typed reaches the draft on its own, and the page shows it already; a selection changes nothing in it
        if [.typed, .selected].contains(message.action) { return }
        showStatus()
        folder?.reviewChanged()
        if message.action != .shown { push() }
    }

    private func perform(_ step: ReviewPage.Step) {
        switch step {
        case .none: break
        case .unanswered(let keys):
            push()
            open("return agtermReview.unanswered(keys)", ["keys": keys])
        case .whole:
            guard let page, !isLayingOut else { return }
            page.whole.toggle()
            layOut()
        case .open(let url): host.openLink(url)
        case .selected(let text): host.selected(text)
        case .go(let target, let writes): folder?.jump(to: target, writes: writes)
        }
    }

    // MARK: From the app

    /// submit is a press on a Submit button outside the page.
    func submit() {
        Task {
            guard await catchUp() else { return model?.report("Not submitted, the page does not answer") ?? () }
            if let page { perform(page.submit()) } else { model?.submit() }
        }
    }

    /// later is a press on a Later button outside the page.
    func later() {
        Task {
            guard await catchUp() else { return model?.report("Not put aside, the page does not answer") ?? () }
            model?.later()
        }
    }

    /// stepBack closes the innermost thing open on the page, and at last the review, which asks first when it holds anything.
    func stepBack() {
        if isFilled { tell("agtermReview.back()") } else { cancel() }
    }

    func cancel() {
        if let model { return model.cancel() }
        // with its record gone nothing can answer the review, and only its page is left
        if ReviewRegistry.shared.entry(review) == nil { leave() }
    }

    private func leave() { _ = sink?.closePageOnRequest(pageID) }

    func saveAgain() { model?.saveAgain(ReviewAnchor()) }

    func toggleNotes() { tell("agtermReview.toggleNotes()") }

    func writeFileNote() {
        taken?()
        tell("agtermReview.fileNote()")
    }

    func showList(_ kind: String) { open("return agtermReview.list(kind)", ["kind": kind]) }

    // MARK: Leaving

    private enum Last { case none, text(editor: Int, String), unknown }

    /// catchUp takes the text of the open editor as the page has it now, which a message may still be bringing. False when
    /// the page did not say, so some of that text may be missing. `locking` stops the typing until then, for a page that
    /// is about to end or to leave; one that may stay would drop a key typed meanwhile.
    private func catchUp(locking: Bool = true) async -> Bool {
        guard isShowing else { return true }
        flushes += 1
        let flush = flushes, last = await lastText(locking ? flush : 0)
        if case .text(let editor, let text) = last { page?.hear(editor: editor, text: text) }
        flushed = max(flushed, flush)
        push()
        if case .unknown = last { return false }
        return true
    }

    private func lastText(_ flush: Int) async -> Last {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Last, Never>? = continuation
            func finish(_ last: Last) {
                waiting?.resume(returning: last)
                waiting = nil
            }
            webView.callAsyncJavaScript("return agtermReview.last(flush)", arguments: ["flush": flush], in: nil, in: Self.world) { answer in
                guard let last = (try? answer.get()) as? [String: Any] else { return finish(.unknown) }
                if let editor = last["editor"] as? Int, let text = last["text"] as? String { finish(.text(editor: editor, text)) } else { finish(.none) }
            }
            Task {
                try? await Task.sleep(for: .seconds(3))
                finish(.unknown)
            }
        }
    }

    /// handOver saves and closes the open editor before the review goes to another screen, and says why it could not.
    private func handOver() async -> String? {
        if let parting { return await parting.value }
        return await saveEditor()
    }

    /// leaveFile closes the open editor with its text saved, before another file takes the page. False leaves it open.
    func leaveFile() async -> Bool {
        guard await catchUp() else {
            model?.report("Not saved, the page does not answer")
            return false
        }
        return model?.leave() ?? true
    }

    /// leaving is the one last hand-over of this page, whether it closes first or the next screen asks first.
    private func leaving() async -> String? {
        if let parting { return await parting.value }
        let parting = Task {
            let problem = await saveEditor()
            if problem != nil, replica == nil { ReviewRegistry.shared.noteLoss(review) }
            return problem
        }
        self.parting = parting
        return await parting.value
    }

    private func saveEditor() async -> String? {
        guard await catchUp() else { return ReviewFlush.lossNotice }
        return model?.handOver()
    }

    /// close takes the last of what was typed, for which the web view lives on until then.
    func close() {
        guard !closed else { return }
        closed = true
        endWaits(false)
        Task {
            _ = await leaving()
            model?.close()
            ReviewRegistry.shared.removeScreen(self, of: review)
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: Self.world)
        }
    }

    // accepts only the page's own messages from its main frame
    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var bridge: ReviewPageBridge?

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let sent = ReviewPageMessage(message.body) else { return }
            bridge?.take(sent)
        }
    }
}

extension ReviewPageBridge: ReviewScreen {
    var name: String { "this Mac" }

    func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        // an app that ends at once waits for nothing after this
        model?.store()
        Task {
            let answered = await catchUp(locking: false)
            guard let model else { return done(.saved) }
            // a page that began to leave meanwhile has later text
            if let parting {
                if let problem = await parting.value { return done(.refused(problem)) }
            } else {
                guard answered else { return done(.refused("the page does not answer")) }
                guard model.store() else { return done(.refused(model.problem ?? "the review took no change")) }
            }
            done(ReviewRegistry.shared.saveAgain(review) ? .saved : .unsaved)
        }
    }

    func resume() {}

    func part() async { _ = await leaving() }
}
