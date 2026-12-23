import agtermCore
import Foundation
import Observation
import UIKit

/// PageSession is a host's page session shown on the phone: a view of its page with no terminal. Leaving it ends the
/// phone's view only; the page stays open on the host. A Mac window's sidebar panel shows the same way.
@MainActor
@Observable
final class PageSession {
    enum Phase: Equatable {
        case opening
        case live
        case reconnecting
        case failed(String)
        case gone
        case closed
    }

    struct Environment {
        var run: @MainActor (_ argv: [String]) async -> (status: Int32, stdout: String)
        var pageHost: PageHost
        var sleep: RemoteCatalogClient.Sleep
    }

    let sessionID: UUID
    let window: UUID?
    let host: PaneSession.Host
    private(set) var name: String
    private(set) var phase = Phase.opening
    /// refusal is why the Mac refused the panel page's last session command, shown over the page for `refusalTime`: a
    /// `data-agterm` button says nothing itself.
    private(set) var refusal: String?
    static let refusalTime: TimeInterval = 6
    /// dark keeps the applied look until a file page can reload over its new channel.
    private var dark = SystemAppearance.shared.dark
    @ObservationIgnored private(set) lazy var pages = PanePages(session: sessionID, environment: pageEnvironment())

    @ObservationIgnored private let env: Environment
    @ObservationIgnored private let claim: [String]
    /// panelPage is a window's sidebar panel page, whose page keeps no text and whose own commands act on the Mac's
    /// panel while it is still this page; nil for a page session.
    @ObservationIgnored private let panelPage: UUID?
    private var panel: Bool { panelPage != nil }
    @ObservationIgnored private var keyboard: NSObjectProtocol?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var clearing: Task<Void, Never>?

    init(session: CatalogSession, window: UUID?, host: PaneSession.Host, environment: Environment) {
        sessionID = session.id
        name = session.fields.name
        self.window = window
        self.host = host
        env = environment
        // the page shows with its file drops refused, as one over a pane does
        claim = ["session", "overlay", "page-attach", "--accept-files", "--target", session.id.uuidString]
        panelPage = nil
    }

    /// init(panel:) shows `window`'s sidebar panel, which the Mac serves under the window's id.
    init(panel: CatalogPanel, window: UUID, host: PaneSession.Host, environment: Environment) {
        sessionID = window
        name = panel.title
        self.window = window
        self.host = host
        env = environment
        claim = ["sidebar", "panel", "attach", "--window", window.uuidString]
        panelPage = panel.page
        // a field the text guard cannot see, as one in a closed shadow root, still never keeps the keyboard
        keyboard = NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pages.pages.forEach { $0.view?.webView.endEditing(true) } }
        }
    }

    func open() {
        guard phase != .gone, phase != .closed else { return }
        if phase != .reconnecting { phase = .opening }
        ask(after: 0)
    }

    private func ask(after delay: TimeInterval) {
        asking?.cancel()
        asking = Task {
            if delay > 0 { await env.sleep(delay) }
            await ask()
        }
    }

    func connected() {
        if phase == .opening || phase == .reconnecting { open() }
        // a web page has no channel whose return would load it again after iOS ended its process in the background
        if phase == .live { pages.reloadFailed() }
    }

    func catalog(_ session: CatalogSession?) {
        guard phase != .closed else { return }
        guard let session else { return end(.gone) }
        name = session.fields.name
    }

    func close() {
        end(.closed)
    }

    /// reloadPanel loads a sidebar panel's file again after a reload asked on the Mac.
    func reloadPanel() {
        if phase == .live { pages.reloadOriginal() }
    }

    /// shownTitle is what the page loaded here calls itself, or its file's name; nil before it loaded.
    var shownTitle: String? {
        guard let page = pages.covering?.overlay else { return nil }
        if let title = page.current?.title, !title.isEmpty { return title }
        return page.loadState == .loaded ? page.identity : nil
    }

    private func refused(_ reason: String) {
        guard panel, reason == HtmlBridgeError.unnamedSession.message else { return }
        refusal = reason
        clearing?.cancel()
        clearing = Task {
            await env.sleep(Self.refusalTime)
            if !Task.isCancelled { refusal = nil }
        }
    }

    func clearRefusal() {
        clearing?.cancel()
        refusal = nil
    }

    private func end(_ phase: Phase) {
        clearRefusal()
        if let keyboard, phase == .closed || phase == .gone {
            NotificationCenter.default.removeObserver(keyboard)
            self.keyboard = nil
        }
        asking?.cancel()
        asking = nil
        pages.takeDown()
        self.phase = phase
    }

    private enum Answer {
        case page(PresentationPage)
        case refused(String)
        case unreachable
    }

    private func ask() async {
        var failures = 0
        while !Task.isCancelled {
            let answer = await attach()
            guard !Task.isCancelled else { return }
            switch answer {
            case .page(let page): return show(page)
            case .refused(let reason):
                pages.takeDown()
                phase = .failed(reason)
                return
            case .unreachable:
                failures += 1
                phase = .reconnecting
                await env.sleep(RemoteRetryBackoff.delay(afterFailures: failures))
            }
        }
    }

    // a panel loads afresh each time: the Mac may have replaced it with another page of the same file meanwhile, or
    // reloaded it while the channel was down
    private func show(_ page: PresentationPage) {
        if panel || !pages.rejoin(page) {
            pages.takeDown()
            if let refusal = pages.request(page, shownPane: sessionID) {
                phase = .failed(refusal)
                return
            }
        }
        phase = .live
        pages.interactiveChanged(true)
        applyTheme()
    }

    /// closeOnMac closes the panel there for its page's own `window.close()`, as the Mac's panel does; the catalog then
    /// removes it here. A close the Mac did not take loads the page again.
    private func closeOnMac() {
        guard let panelPage, let argv = try? RemoteSession.controlCommand(
            host: host.address, arguments: SessionAction.panelArguments("close", window: sessionID, page: panelPage))
        else { return end(.closed) }
        pages.takeDown()
        phase = .opening
        asking?.cancel()
        asking = Task {
            let result = await env.run(argv)
            guard !Task.isCancelled else { return }
            if case .ok = SessionAction.reply(status: result.status, stdout: result.stdout, host: host.name) { return end(.closed) }
            await ask()
        }
    }

    func theme(background: String?) -> HtmlOverlayTheme { .phone(background: background, dark: dark) }

    /// applyTheme gives the page the app's current look. A file page reloads for it, so without a channel it waits for `show`.
    func applyTheme() {
        guard phase == .live else { return }
        dark = SystemAppearance.shared.dark
        for page in pages.pages {
            let theme = theme(background: page.backgroundColor)
            // a page with its own light and dark styles is told which to use, since its own background may differ
            page.view?.webView.overrideUserInterfaceStyle = theme.dark ? .dark : .light
            page.view?.applyTheme(theme)
        }
    }

    private func attach() async -> Answer {
        guard let argv = try? RemoteSession.controlCommand(host: host.address, arguments: claim) else {
            return .refused("\(host.name) cannot be addressed")
        }
        let result = await env.run(argv)
        guard result.status >= 0 else { return .unreachable }
        switch SessionAction.reply(status: result.status, stdout: result.stdout, host: host.name) {
        // no reply is agterm restarting there, which says nothing about the page
        case .unanswered: return .unreachable
        case .refused(PageAttachmentBook.loopbackRefusal):
            return .refused("\(name) is a page on \(host.name)'s localhost, which opens only there")
        case .refused(let reason): return .refused(reason)
        case .ok(let result):
            guard let page = result?.companionPage else { return .refused("\(host.name) did not hand the page over") }
            // the catalog names the panel this view is for; a newer one comes with its own view
            if let panelPage, page.page != panelPage.uuidString { return .refused("The panel changed on the Mac") }
            return .page(page)
        }
    }

    private func pageEnvironment() -> PageEnvironment {
        PageEnvironment(
            address: host.address, link: env.pageHost,
            answer: { [weak self] in self?.answered($0) },
            ownSession: true,
            ownCommandsLocal: !panel,
            interactive: { [weak self] in self?.phase == .live || self?.phase == .reconnecting },
            refused: { [weak self] in self?.refused($0) },
            covered: {},
            build: { [weak self, panel] overlay, sink, background, replica in
                let theme = HtmlOverlayTheme.phone(background: background, dark: self?.dark ?? true)
                let view = HtmlOverlayPage(overlay: overlay, sink: sink, backgroundColor: background, theme: theme,
                                           browser: PhoneBrowser(), sharing: PhoneSharing(),
                                           storage: PhoneBrowserStore.storage(persistent: overlay.persistent), replica: replica,
                                           prepare: { $0.refusesText = panel })
                view.webView.overrideUserInterfaceStyle = theme.dark ? .dark : .light
                return view
            })
    }

    private func answered(_ body: PresentationFrame.Body) {
        guard case .pageClosed(let change) = body else { return }
        guard change.reason == PresentationPageChange.channelLost else {
            if panel { return closeOnMac() }
            return end(.closed)
        }
        phase = .reconnecting
        // a host that hands the page over and ends its channel each time is not asked in a tight loop
        ask(after: RemoteRetryBackoff.delay(afterFailures: 1))
    }
}

extension PageSession: Hashable {
    nonisolated static func == (lhs: PageSession, rhs: PageSession) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
