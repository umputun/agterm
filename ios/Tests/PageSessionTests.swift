import agtermCore
import Foundation
import Testing
import UIKit
import WebKit
@testable import agterm

@MainActor
struct PageSessionTests {
    final class Channel: PageServeTransport {
        private(set) var paths: [String] = []
        private(set) var requests: [String] = []
        private var onLine: (@MainActor (Data) -> Void)?
        private var onClose: (@MainActor () -> Void)?

        func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
            (self.onLine, self.onClose) = (onLine, onClose)
        }

        func send(_ line: Data) -> Bool {
            guard onLine != nil else { return false }
            let frame = try? PageServeCodec.decode(line.dropLast())
            if case .bridge(let id, let request) = frame {
                requests.append(request)
                Task { deliver(.reply(id: id, response: #"{"ok":true}"#)) }
                return true
            }
            guard case .resource(let id, let path)? = frame else { return true }
            paths.append(path)
            Task {
                deliver(.head(id: id, mimeType: "text/html"))
                deliver(.chunk(id: id, data: Data("<title>\(path)</title>".utf8)))
                deliver(.end(id: id))
            }
            return true
        }

        func lineHandled() {}

        func close() { onLine = nil }

        func drop() {
            onLine = nil
            onClose?()
        }

        private func deliver(_ frame: PageServeFrame) {
            if let line = try? PageServeCodec.encode(frame) { onLine?(line.dropLast()) }
        }
    }

    private func waitForPage(_ session: PageSession) async -> Bool {
        await eventually(30) {
            guard let page = session.pages.covering, let web = page.view?.webView else { return false }
            if web.window == nil {
                guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return false }
                web.frame = window.bounds
                window.addSubview(web)
            }
            return page.overlay.loadState == .loaded
        }
    }

    @Test func aPageCanEmitUntilItsChannelDrops() async throws {
        let offered = PresentationPage(page: UUID().uuidString, token: "token", source: .file(path: "/docs/index.html", grantRoot: "/docs"),
                                       identity: "index.html", chromeless: false, javascript: true, navigation: true, browse: false,
                                       persistent: false, backgroundColor: nil, pane: nil, sizePercent: nil, follow: false)
        let response = ControlResponse(ok: true, result: ControlResult(companionPage: offered))
        let reply = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        let channel = Channel()
        let host = PageHost(channel: { _ in channel }, forward: { _, _ in nil }, upgradeKey: { .current })
        let session = PageSession(session: CatalogFixture.session("docs"), window: nil, host: .init(name: "studio", address: "127.0.0.1"),
                                  environment: .init(run: { _ in (0, reply) }, pageHost: host, sleep: ManualSleep().sleep))
        defer { session.close() }
        session.open()
        try #require(await waitForPage(session))
        let view = try #require(session.pages.covering?.view)
        func send() {
            let script = "agterm.emit('task.done').then(() => document.title = 'sent', () => document.title = 'refused')"
            view.webView.evaluateJavaScript(script, completionHandler: nil)
        }
        send()
        try #require(await eventually { view.webView.title == "sent" })
        channel.drop()
        send()
        try #require(await eventually { view.webView.title == "refused" })
        #expect(channel.requests.count == 1)
    }

    @Test func aHostRestartKeepsThePageAndLoadsAgainWhatFailedMeanwhile() async throws {
        var asks = 0
        let reply = { () -> (Int32, String) in
            asks += 1
            guard asks != 2 else { return (1, "") }
            let offered = PresentationPage(page: UUID().uuidString, token: "t\(asks)", source: .file(path: "/docs/index.html", grantRoot: "/docs"),
                                           identity: "index.html", chromeless: false, javascript: false, navigation: true, browse: false,
                                           persistent: false, backgroundColor: nil, pane: nil, sizePercent: nil, follow: false)
            let response = ControlResponse(ok: true, result: ControlResult(companionPage: offered))
            return (0, (try? JSONEncoder().encode(response)).map { String(decoding: $0, as: UTF8.self) } ?? "")
        }
        let sleep = ManualSleep()
        var channels: [Channel] = []
        let host = PageHost(channel: { _ in channels.append(Channel()); return channels[channels.count - 1] },
                            forward: { _, _ in nil }, upgradeKey: { .current })
        let session = PageSession(session: CatalogFixture.session("docs"), window: nil, host: .init(name: "studio", address: "127.0.0.1"),
                                  environment: .init(run: { _ in reply() }, pageHost: host,
                                                     sleep: sleep.sleep))
        defer { session.close() }
        session.open()
        let loaded = await waitForPage(session)
        try #require(loaded, "phase \(session.phase), requests \(channels.first?.paths ?? []), load \(String(describing: session.pages.covering?.overlay.loadState))")
        let page = try #require(session.pages.covering)
        let view = try #require(page.view)
        view.webView.evaluateJavaScript("location.href = 'second.html'", completionHandler: nil)
        try #require(await eventually(30) { page.overlay.loadState == .loaded && view.webView.title == "/docs/second.html" })

        channels[0].drop()
        #expect(session.phase == .reconnecting)
        session.pages.reload(page)
        try #require(await eventually(30) { page.overlay.loadState == .failed })
        try #require(await eventually { !sleep.pending.isEmpty })
        sleep.pending.forEach { sleep.fire($0) }
        try #require(await eventually { asks == 2 && !sleep.pending.isEmpty })
        #expect(session.phase == .reconnecting && session.pages.covering === page)
        sleep.pending.forEach { sleep.fire($0) }

        try #require(await eventually(30) { session.phase == .live && page.overlay.loadState == .loaded })
        #expect(channels.count == 2 && channels[1].paths.first == "/docs/second.html")
        #expect(session.pages.covering === page && page.view === view)
    }
}
