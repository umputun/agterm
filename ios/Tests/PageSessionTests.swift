import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct PageSessionTests {
    final class Channel: PageServeTransport {
        private(set) var paths: [String] = []
        private var onLine: (@MainActor (Data) -> Void)?
        private var onClose: (@MainActor () -> Void)?

        func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
            (self.onLine, self.onClose) = (onLine, onClose)
        }

        func send(_ line: Data) -> Bool {
            guard onLine != nil else { return false }
            guard case .resource(let id, let path)? = try? PageServeCodec.decode(line.dropLast()) else { return true }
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
        let probeStart = Date()
        session.open()
        try #require(await eventually(60) { session.pages.covering?.overlay.loadState == .loaded })
        print("PROBE wait 1 done at \(Date().timeIntervalSince(probeStart))")
        let page = try #require(session.pages.covering)
        let view = try #require(page.view)
        view.webView.evaluateJavaScript("location.href = 'second.html'", completionHandler: nil)
        try #require(await eventually(60) { page.overlay.loadState == .loaded && view.webView.title == "/docs/second.html" })
        print("PROBE wait 2 done at \(Date().timeIntervalSince(probeStart))")

        channels[0].drop()
        #expect(session.phase == .reconnecting)
        session.pages.reload(page)
        try #require(await eventually { page.overlay.loadState == .failed })
        print("PROBE wait 3 done at \(Date().timeIntervalSince(probeStart))")
        try #require(await eventually { !sleep.pending.isEmpty })
        print("PROBE wait 4 done at \(Date().timeIntervalSince(probeStart))")
        sleep.pending.forEach { sleep.fire($0) }
        try #require(await eventually { asks == 2 && !sleep.pending.isEmpty })
        print("PROBE wait 5 done at \(Date().timeIntervalSince(probeStart))")
        #expect(session.phase == .reconnecting && session.pages.covering === page)
        sleep.pending.forEach { sleep.fire($0) }

        try #require(await eventually { session.phase == .live && page.overlay.loadState == .loaded })
        print("PROBE wait 6 done at \(Date().timeIntervalSince(probeStart))")
        #expect(channels.count == 2 && channels[1].paths.first == "/docs/second.html")
        #expect(session.pages.covering === page && page.view === view)
    }
}
