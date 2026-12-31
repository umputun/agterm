import Foundation
import Testing
@testable import agtermCore

@MainActor
struct HtmlOverlayTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}
    }

    let store = makeStore()
    let workspace: Workspace
    let session: Session

    init() throws {
        workspace = store.addWorkspace(name: "work")
        session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
    }

    private func page(_ file: String = "/tmp/a/report.html", grant: String? = nil) -> HtmlOverlay {
        HtmlOverlay(source: .file(path: file, grantRoot: grant))
    }

    private func web(_ url: String) throws -> HtmlOverlay {
        HtmlOverlay(source: .url(try #require(URL(string: url))))
    }

    private func split() {
        store.toggleSplit(session.id)
        session.surface = SpySurface(paneToken: "left")
        session.splitSurface = SpySurface(paneToken: "right")
    }

    private func recordReleases() -> () -> [UUID] {
        var released: [UUID] = []
        HtmlOverlayReleases.shared.onRelease = { released.append($0) }
        return { released }
    }

    @Test(arguments: [
        ("/a/b/report.html", String?.none, true),
        ("/a/b/report.html", "/a/b", true),
        ("/a/b/report.html", "/a", true),
        ("/a/b/report.html", "/a/b/report.html", false),
        ("/a/b/./report.html", "/a/b/report.html/", false),
        ("/a/bc/report.html", "/a/b", false),
        ("/x/report.html", "/a", false),
        ("relative/report.html", String?.none, false),
        ("/a/report.html", "relative", false),
    ])
    func grantContainment(_ file: String, _ grant: String?, _ valid: Bool) {
        #expect((HtmlOverlay.grantError(file: file, grantRoot: grant) == nil) == valid)
    }

    @Test(arguments: [
        ("/", false),
        ("/Users/me", false),
        ("/Users/me/", false),
        ("/Users/me/./", false),
        ("/Users/me/docs", true),
        ("/Users", true),
    ])
    func grantRefusesRootAndHome(_ grant: String, _ valid: Bool) {
        let error = HtmlOverlay.grantError(file: "/Users/me/docs/report.html", grantRoot: grant, home: "/Users/me")
        #expect((error == nil) == valid)
        if !valid { #expect(error == "cwd must not be / or the home directory") }
    }

    @Test(arguments: [
        ("file:///tmp/a/report.html", HtmlNavigationTarget.mainFrame, false, String?.none, HtmlNavigationDecision.cancel),
        ("file:///tmp/a/report.html", .mainFrame, false, "/tmp/a", .allow),
        ("file:///tmp/a/report.html#section", .mainFrame, true, "/tmp/a", .allow),
        ("file:///tmp/a/other.html", .mainFrame, true, nil, .cancel),
        ("about:blank", .mainFrame, false, nil, .allow),
        ("about:blank#section", .mainFrame, true, nil, .allow),
        ("file:///tmp/a/other.html", .mainFrame, true, "/tmp/a", .allow),
        ("file:///tmp/a/frame.html", .subframe, false, "/tmp/a", .allow),
        ("file:///etc/passwd", .mainFrame, true, "/tmp/a", .cancel),
        ("file:///tmp/ab/x.html", .subframe, false, "/tmp/a", .cancel),
        ("https://example.com/", .mainFrame, true, nil, .openExternal),
        ("http://example.com/", .mainFrame, true, nil, .openExternal),
        ("https://example.com/", .mainFrame, false, nil, .cancel),
        ("https://example.com/", .subframe, false, nil, .cancel),
        ("https://example.com/", .subframe, true, nil, .openExternal),
        ("https://example.com/", .newWindow, true, nil, .openExternal),
        ("https://example.com/", .newWindow, false, nil, .cancel),
        ("file:///tmp/a/report.html", .newWindow, true, nil, .cancel),
        ("about:blank", .subframe, false, nil, .allow),
        ("mailto:a@example.com", .mainFrame, true, nil, .cancel),
        ("x-custom://open", .mainFrame, true, nil, .cancel),
        ("data:text/html,hi", .mainFrame, false, nil, .cancel),
    ])
    func navigationPolicy(_ url: String, _ target: HtmlNavigationTarget, _ userActivated: Bool, _ grant: String?,
                          _ decision: HtmlNavigationDecision) throws {
        let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
        #expect(HtmlNavigationPolicy.decide(action, overlay: page(grant: grant)) == decision)
    }

    @Test(arguments: [
        ("http://localhost:5173/about", HtmlNavigationTarget.mainFrame, false, HtmlNavigationDecision.allow),
        ("http://LOCALHOST:5173/", .mainFrame, true, .allow),
        ("http://localhost:5174/", .mainFrame, false, .cancel),
        ("http://localhost:5174/", .mainFrame, true, .openExternal),
        ("https://localhost:5173/", .mainFrame, false, .cancel),
        ("https://example.com/", .mainFrame, true, .openExternal),
        ("https://example.com/", .mainFrame, false, .cancel),
        ("https://example.com/embed", .subframe, false, .allow),
        ("http://localhost:5173/", .newWindow, true, .openExternal),
        ("http://localhost:5173/", .newWindow, false, .cancel),
        ("about:blank", .mainFrame, false, .allow),
        ("about:srcdoc", .subframe, false, .allow),
        ("file:///tmp/a/report.html", .mainFrame, true, .cancel),
        ("file:///tmp/a/report.html", .subframe, false, .cancel),
        ("mailto:a@example.com", .mainFrame, true, .cancel),
    ])
    func urlPagePolicy(_ url: String, _ target: HtmlNavigationTarget, _ userActivated: Bool,
                       _ decision: HtmlNavigationDecision) throws {
        let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
        #expect(HtmlNavigationPolicy.decide(action, overlay: try web("http://localhost:5173/")) == decision)
    }

    @Test(arguments: [
        ("http://localhost:5173/about", HtmlNavigationTarget.mainFrame, false, HtmlNavigationDecision.allow),
        ("https://example.com/", .mainFrame, true, .allow),
        ("https://example.com/", .mainFrame, false, .allow),
        ("http://localhost:5174/", .mainFrame, false, .allow),
        ("https://example.com/embed", .subframe, false, .allow),
        ("https://example.com/", .newWindow, true, .openExternal),
        ("https://example.com/", .newWindow, false, .cancel),
        ("about:blank", .mainFrame, false, .allow),
        ("file:///tmp/a/report.html", .mainFrame, true, .cancel),
        ("file:///tmp/a/report.html", .subframe, false, .cancel),
        ("mailto:a@example.com", .mainFrame, true, .cancel),
        ("x-custom://open", .mainFrame, true, .cancel),
        ("data:text/html,hi", .mainFrame, false, .cancel),
    ])
    func browsingPagePolicy(_ url: String, _ target: HtmlNavigationTarget, _ userActivated: Bool,
                            _ decision: HtmlNavigationDecision) throws {
        let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
        let overlay = HtmlOverlay(source: .url(try #require(URL(string: "http://localhost:5173/"))), browse: true)
        #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == decision)
    }

    @Test(arguments: [
        ("http://127.0.0.1:8792/frame.html", HtmlNavigationTarget.subframe, false, HtmlNavigationDecision.allow),
        ("http://127.0.0.1:8792/next", .mainFrame, false, .allow),
        ("https://example.com/embed", .subframe, false, .cancel),
        ("https://example.com/embed", .subframe, true, .openExternal),
        ("http://localhost:8792/frame.html", .subframe, false, .cancel),
        ("http://127.0.0.1:8793/frame.html", .subframe, false, .cancel),
        ("https://example.com/", .mainFrame, false, .cancel),
        ("about:srcdoc", .subframe, false, .allow),
    ])
    func chromelessPagePolicyKeepsFramesOnItsOrigin(_ url: String, _ target: HtmlNavigationTarget, _ userActivated: Bool,
                                                    _ decision: HtmlNavigationDecision) throws {
        let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
        let overlay = HtmlOverlay(source: .url(try #require(URL(string: "http://127.0.0.1:8792/"))), chromeless: true)
        #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == decision)
    }

    @Test(arguments: [
        ("https://login.example/sso?next=1", "https://login.example"),
        ("http://localhost:5173/other", "http://localhost:5173"),
        ("about:blank", "about:blank"),
    ])
    func browsingIdentityIsTheOriginOfTheShownDocument(_ shown: String, _ identity: String) throws {
        var overlay = HtmlOverlay(source: .url(try #require(URL(string: "http://localhost:5173/app"))), browse: true)
        #expect(overlay.identity == "http://localhost:5173")
        overlay.current = HtmlPageInfo(page: shown, title: "https://bank.example", canGoBack: true, canGoForward: false)
        #expect(overlay.identity == identity)
    }

    @Test(arguments: [
        ("https://trusted.example@attacker.example/path", "https://attacker.example"),
        ("http://127.0.0.1:5173/", "http://127.0.0.1:5173"),
    ])
    func originNamesTheRealHost(_ address: String, _ origin: String) throws {
        #expect(HtmlSource.origin(of: try #require(URL(string: address))) == origin)
    }

    @Test func pageJavaScriptIsOffUnlessAsked() {
        let source = HtmlSource.file(path: "/a/r.html", grantRoot: nil)
        #expect(!HtmlOverlay(source: source).javascript)
        #expect(HtmlOverlay(source: source, javascript: true).javascript)
        #expect(!HtmlOverlay(source: source).persistent)
        #expect(HtmlOverlay(source: source, persistent: true).persistent)
    }

    @Test(arguments: [
        ("agterm-page://OWN/index.html", HtmlNavigationTarget.mainFrame, false, HtmlNavigationDecision.allow),
        ("agterm-page://own/sub/b.html", .subframe, false, .allow),
        ("agterm-page://\(UUID().uuidString)/index.html", .mainFrame, false, .cancel),
        ("file:///tmp/a/index.html", .mainFrame, false, .cancel),
        ("https://example.com/", .mainFrame, true, .openExternal),
        ("https://example.com/", .mainFrame, false, .cancel),
        ("about:blank", .mainFrame, false, .allow),
    ])
    func replicaPolicyAllowsOnlyItsOwnSchemeOrigin(_ url: String, _ target: HtmlNavigationTarget, _ userActivated: Bool,
                                                   _ expected: HtmlNavigationDecision) throws {
        let overlay = HtmlOverlay(source: .replica(path: "/origin/docs/index.html", content: .html), replicaOf: UUID())
        let resolved = url.replacingOccurrences(of: "OWN", with: overlay.id.uuidString)
            .replacingOccurrences(of: "own", with: overlay.id.uuidString.lowercased())
        let action = HtmlNavigationAction(url: try #require(URL(string: resolved)), target: target, userActivated: userActivated)
        #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == expected)
    }

    @Test(arguments: [
        ("https://example.com/", HtmlNavigationTarget.mainFrame, true, HtmlNavigationDecision.openExternal),
        ("http://example.com/a", .newWindow, true, .openExternal),
        ("https://example.com/", .mainFrame, false, .cancel),
        ("https://example.com/", .subframe, false, .cancel),
        ("about:blank#intro", .mainFrame, true, .allow),
        ("file:///tmp/notes/other.md", .mainFrame, true, .cancel),
        ("javascript:alert(1)", .mainFrame, true, .cancel),
        ("data:text/html,x", .mainFrame, true, .cancel),
    ])
    func markdownPagePolicyHandsWebLinksOutAndKeepsEverythingElse(_ url: String, _ target: HtmlNavigationTarget,
                                                                  _ userActivated: Bool, _ expected: HtmlNavigationDecision) throws {
        let overlay = HtmlOverlay(source: .markdown(path: "/tmp/notes/readme.md"))
        let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
        #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == expected)
    }

    @Test(arguments: [
        ("https://example.com/", HtmlNavigationTarget.mainFrame, true, HtmlNavigationDecision.openExternal),
        ("https://example.com/", .mainFrame, false, .cancel),
        ("https://example.com/", .subframe, false, .cancel),
        ("about:blank", .mainFrame, false, .allow),
        ("file:///tmp/agdoc/other.html", .mainFrame, true, .cancel),
        ("file:///etc/passwd", .subframe, false, .cancel),
        ("javascript:alert(1)", .mainFrame, true, .cancel),
        ("data:text/html,x", .mainFrame, true, .cancel),
    ])
    func documentPagePolicyHandsWebLinksOutAndKeepsEverythingElse(_ url: String, _ target: HtmlNavigationTarget,
                                                                  _ userActivated: Bool, _ expected: HtmlNavigationDecision) throws {
        for source in [HtmlSource.document(path: "/tmp/agdoc/pr.html"), .replica(path: "/tmp/agdoc/pr.html", content: .document)] {
            let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
            #expect(HtmlNavigationPolicy.decide(action, overlay: HtmlOverlay(source: source)) == expected)
        }
    }

    @Test(arguments: [
        ("OWN/pdf/1", HtmlNavigationTarget.mainFrame, false, HtmlNavigationDecision.allow),
        ("OWN/pdf/1", .mainFrame, true, .cancel),
        ("OWN/pdf/other", .mainFrame, true, .cancel),
        ("OWN/pdf/1", .subframe, false, .cancel),
        ("agterm-page://00000000-0000-0000-0000-000000000000/pdf/1", .mainFrame, false, .cancel),
        ("https://example.com/", .mainFrame, true, .openExternal),
        ("https://example.com/", .mainFrame, false, .cancel),
        ("file:///tmp/docs/other.pdf", .mainFrame, true, .cancel),
        ("javascript:alert(1)", .mainFrame, true, .cancel),
        ("data:application/pdf,x", .mainFrame, true, .cancel),
        ("about:blank", .mainFrame, true, .cancel),
        ("about:blank", .mainFrame, false, .cancel),
        ("about:srcdoc", .subframe, false, .cancel),
        ("https://example.com/", .newWindow, true, .openExternal),
        ("about:blank", .newWindow, true, .cancel),
    ])
    func pdfPagePolicyLoadsOnlyItsOwnAddressAndHandsWebLinksOut(_ url: String, _ target: HtmlNavigationTarget,
                                                                _ userActivated: Bool, _ expected: HtmlNavigationDecision) throws {
        for source in [HtmlSource.pdf(path: "/tmp/docs/spec.pdf"), .replica(path: "/tmp/docs/spec.pdf", content: .pdf)] {
            let overlay = HtmlOverlay(source: source)
            let own = "\(HtmlSource.replicaScheme)://\(overlay.id.uuidString.lowercased())"
            let action = HtmlNavigationAction(url: try #require(URL(string: url.replacingOccurrences(of: "OWN", with: own))),
                                              target: target, userActivated: userActivated)
            #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == expected)
        }
    }

    @Test(arguments: [
        ("/tmp/notes/readme.md", HtmlNavigationTarget.mainFrame, false, HtmlNavigationDecision.allow),
        ("/tmp/notes/sub/guide.markdown", .mainFrame, true, .allow),
        ("/tmp/notes/a/../readme.md", .mainFrame, true, .allow),
        ("/tmp/notes/../other/x.md", .mainFrame, true, .cancel),
        ("/tmp/notes/%2e%2e/other/x.md", .mainFrame, true, .cancel),
        ("/tmp/other/x.md", .mainFrame, true, .cancel),
        ("/tmp/notes/notes.txt", .mainFrame, true, .cancel),
        ("/tmp/notes/sub/guide.md", .subframe, true, .cancel),
        ("/tmp/notes/sub/guide.md", .newWindow, true, .cancel),
    ])
    func aLinkPageLoadsOnlyItsOwnMarkdownInsideTheGrant(_ path: String, _ target: HtmlNavigationTarget,
                                                        _ userActivated: Bool, _ expected: HtmlNavigationDecision) throws {
        let grant = MarkdownLinkGrant(path: "/tmp/notes/readme.md", root: "/tmp/notes")
        let overlay = HtmlOverlay(source: .markdown(path: "/tmp/notes/readme.md"), navigation: true, markdownLinks: grant)
        let url = try #require(URL(string: "agterm-page://\(overlay.id.uuidString.lowercased())\(path)"))
        let action = HtmlNavigationAction(url: url, target: target, userActivated: userActivated)
        #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == expected)
    }

    @Test func aLinkPageRefusesAnotherPagesAddressAndAPageWithoutAGrant() throws {
        let grant = MarkdownLinkGrant(path: "/tmp/notes/readme.md", root: "/tmp/notes")
        let linked = HtmlOverlay(source: .markdown(path: "/tmp/notes/readme.md"), navigation: true, markdownLinks: grant)
        let plain = HtmlOverlay(source: .markdown(path: "/tmp/notes/readme.md"))
        let other = try #require(URL(string: "agterm-page://\(UUID().uuidString.lowercased())/tmp/notes/readme.md"))
        let own = try #require(URL(string: "agterm-page://\(plain.id.uuidString.lowercased())/tmp/notes/readme.md"))
        let web = try #require(URL(string: "https://example.com/x.md"))

        #expect(HtmlNavigationPolicy.decide(HtmlNavigationAction(url: other, target: .mainFrame, userActivated: true), overlay: linked) == .cancel)
        #expect(HtmlNavigationPolicy.decide(HtmlNavigationAction(url: own, target: .mainFrame, userActivated: true), overlay: plain) == .cancel)
        #expect(HtmlNavigationPolicy.decide(HtmlNavigationAction(url: web, target: .mainFrame, userActivated: true), overlay: linked) == .openExternal)
        #expect(HtmlNavigationPolicy.decide(HtmlNavigationAction(url: web, target: .mainFrame, userActivated: false), overlay: linked) == .cancel)
    }

    @Test(arguments: [
        ("about:blank", HtmlNavigationTarget.mainFrame, false, HtmlNavigationDecision.allow),
        ("about:blank", .mainFrame, true, .allow),
        ("about:blank", .subframe, false, .cancel),
        ("about:blank", .newWindow, true, .cancel),
        ("about:srcdoc", .mainFrame, false, .cancel),
        ("about:blank#x", .mainFrame, true, .cancel),
        ("https://example.com/", .mainFrame, true, .cancel),
        ("http://example.com/a", .newWindow, true, .cancel),
        ("file:///tmp/src/main.go", .mainFrame, true, .cancel),
        ("javascript:alert(1)", .mainFrame, true, .cancel),
        ("data:text/html,x", .mainFrame, true, .cancel),
    ])
    func textPagePolicyAllowsOnlyItsOwnBlankDocument(_ url: String, _ target: HtmlNavigationTarget,
                                                     _ userActivated: Bool, _ expected: HtmlNavigationDecision) throws {
        let overlay = HtmlOverlay(source: .text(path: "/tmp/src/main.go", line: 4))
        let action = HtmlNavigationAction(url: try #require(URL(string: url)), target: target, userActivated: userActivated)
        #expect(HtmlNavigationPolicy.decide(action, overlay: overlay) == expected)
    }

    @Test(arguments: [
        ("http://localhost:5173/", true),
        ("https://example.com/docs?q=1#top", true),
        ("HTTPS://example.com", true),
        ("http://127.0.0.1:8000", true),
        ("http://[::1]:8080/", true),
        ("ftp://example.com/", false),
        ("file:///tmp/r.html", false),
        ("localhost:5173", false),
        ("/tmp/r.html", false),
        ("http://", false),
        ("javascript:alert(1)", false),
        ("", false),
    ])
    func webURLAcceptsOnlyAbsoluteHttpWithAHost(_ text: String, _ valid: Bool) {
        #expect((HtmlSource.webURL(text) != nil) == valid)
    }

    @Test(arguments: [
        ("http://127.0.0.1:8792/", true),
        ("https://127.0.0.1/app", true),
        ("http://[::1]:8792/", true),
        ("http://localhost:5173/", true),
        ("http://LOCALHOST/", true),
        ("http://127.0.0.2/", false),
        ("http://127.1/", false),
        ("http://2130706433/", false),
        ("http://0.0.0.0:8792/", false),
        ("http://[::ffff:127.0.0.1]/", false),
        ("http://localhost./", false),
        ("http://app.localhost/", false),
        ("http://localhost.example.com/", false),
        ("http://example.com/", false),
        ("ftp://127.0.0.1/", false),
        ("localhost:5173", false),
        ("", false),
    ])
    func isLoopbackMatchesOnlyTheExactLoopbackHosts(_ text: String, _ loopback: Bool) {
        #expect(HtmlSource.isLoopback(text) == loopback)
    }

    @Test(arguments: [
        ("http://127.0.0.1:8437", true), ("http://[::1]:80", true), ("http://app.localhost", true),
        ("http://192.168.1.5:3000", true), ("https://10.0.0.7", true), ("http://172.31.0.1", true), ("http://169.254.3.4", true),
        ("http://[fd12:3456::1]", true), ("http://[fe80::1]", true), ("http://nas:5000", true), ("http://3dprinter:8080", true), ("http://studio.local", true),
        ("http://172.32.0.1", false), ("http://8.8.8.8", false), ("http://134744072", false), ("http://0x08080808", false),
        ("http://010.0.0.1", false), ("http://10.1", false), ("http://192.168.1.5.example.com", false),
        ("http://[2001:db8::1]", false), ("http://[fd::1]", false), ("http://local", true), ("http://example.com", false),
        ("report.html", false),
    ])
    func onlyAHostOnTheLocalNetworkLosesItsAddress(_ text: String, _ local: Bool) {
        #expect(HtmlSource.isLocalNetwork(text) == local)
    }

    @Test(arguments: [
        ("http://app.localhost:3000/", true),
        ("https://a.b.LOCALHOST/", true),
        ("http://localhost/", false),
        ("http://127.0.0.1/", false),
        ("http://notlocalhost/", false),
        ("http://localhost.example.com/", false),
        ("http://app.localhost.example.com/", false),
        ("ftp://app.localhost/", false),
        ("app.localhost", false),
    ])
    func isLocalhostNameMatchesOnlyNamesUnderLocalhost(_ text: String, _ name: Bool) {
        #expect(HtmlSource.isLocalhostName(text) == name)
    }

    @Test func sessionWideOpenIsRefusedOverAProgramOrAPage() {
        #expect(store.openOverlay(session.id, command: "htop"))
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == .alreadyOpen)
        #expect(store.closeOverlay(session.id))
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == nil)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == .alreadyOpen)
        #expect(store.openHtmlOverlay(UUID(), pane: nil, overlay: page(), sizePercent: nil) == .unknownSession)
    }

    @Test func paneOpenIsRefusedOverAProgramAPageOrAnUnrenderedPane() {
        split()
        #expect(store.openPaneOverlay(session.id, pane: .left, command: "htop") == nil)
        #expect(store.openHtmlOverlay(session.id, pane: .left, overlay: page(), sizePercent: nil) == .alreadyOpen)
        #expect(store.openHtmlOverlay(session.id, pane: .right, overlay: page(), sizePercent: nil) == nil)
        #expect(store.openHtmlOverlay(session.id, pane: .right, overlay: page(), sizePercent: nil) == .alreadyOpen)
        #expect(session.paneOverlayIsHtml(.right))
        #expect(!session.paneOverlayIsHtml(.left))
    }

    @Test func openIsRefusedWhenAFollowingPaneBelongsToAPresenterWithoutPages() throws {
        let hub = PresentationHub(staleTimeout: 30)
        let presenter = Sink()
        store.presentationHub = hub
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        let notice = try #require(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1"))
        _ = ZmxLeadBook.shared.apply(notice, pane: session.paneIdentity)
        let hello = PresentationHello(version: 1, kinds: [], mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: presenter) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)

        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == .presenter)
        #expect(!session.overlayActive)
    }

    @Test func promotionMovesTheRightPageIntoTheLeftSlot() throws {
        split()
        let released = recordReleases()
        #expect(store.openHtmlOverlay(session.id, pane: .right, overlay: page(), sizePercent: nil) == nil)
        let right = try #require(session.paneOverlay(.right)?.html)

        store.closePrimaryPane(session.id)
        #expect(session.paneOverlay(.left)?.html?.id == right.id)
        #expect(session.paneOverlay(.right) == nil)
        #expect(released().isEmpty)

        #expect(store.closePaneOverlay(session.id, pane: .left))
        #expect(released() == [right.id])
    }

    @Test func sessionCloseReleasesBothKindsOfPageOnce() throws {
        split()
        let released = recordReleases()
        #expect(store.openHtmlOverlay(session.id, pane: .left, overlay: page(), sizePercent: nil) == nil)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == nil)
        let ids = [try #require(session.htmlOverlay?.id), try #require(session.paneOverlay(.left)?.html?.id)]

        store.closeSession(session.id)
        #expect(Set(released()) == Set(ids))
        #expect(released().count == 2)
    }

    @Test func finalizingASoftCloseReleasesThePageOnce() throws {
        let released = recordReleases()
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == nil)
        let id = try #require(session.htmlOverlay?.id)
        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(released().isEmpty)
        store.finalizeAllPendingCloses()
        #expect(released() == [id])
    }

    @Test func aSessionWidePageCoversWithoutBeingAProgram() {
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page(), sizePercent: nil) == nil)
        #expect(session.coverOverlayActive)
        #expect(!session.programOverlayActive)
        #expect(session.topmostSurface == nil)
        #expect(session.focusTarget(wantSplit: false) == nil)
        #expect(session.htmlCovers(nil))
        #expect(!session.htmlCovers(.left))
    }

    @Test func aPanePageLeavesNoTerminalFocusTarget() {
        split()
        session.splitFocused = true
        #expect(store.openHtmlOverlay(session.id, pane: .right, overlay: page(), sizePercent: nil) == nil)
        #expect(session.topmostSurface == nil)
        #expect(session.focusTarget(wantSplit: true) == nil)
        #expect(session.htmlCovers(.right))
    }

    @Test(arguments: [
        (HtmlSource.text(path: "/tmp/app.log", line: nil), true), (.markdown(path: "/tmp/a.md"), true),
        (.image(path: "/tmp/a.png"), true), (.replica(path: "/r/a.log", content: .text(line: nil)), true),
        (.file(path: "/tmp/a.html", grantRoot: nil), false), (.url(URL(string: "http://localhost:5001/")!), false),
        (.document(path: "/tmp/a.html"), false), (.replica(path: "/r/a.html", content: .html), false),
        (.pdf(path: "/tmp/a.pdf"), true), (.replica(path: "/r/a.pdf", content: .pdf), true),
    ])
    func escapeClosesOnlyAViewerByDefault(_ source: HtmlSource, _ closes: Bool) throws {
        let page = HtmlOverlay(source: source)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)

        #expect(store.escapeHtmlOverlay(page.id) == closes)
        #expect(store.htmlOverlaySlot(page.id) == nil ? closes : !closes)
    }

    @Test func escapeClosesOrHidesAWebPageThatAsksForItAndOnlyOnTop() throws {
        let url = try HtmlSource.url(#require(URL(string: "http://localhost:5001/")))
        func open(_ esc: PageEscape?, pane: OverlayPane? = nil) -> UUID {
            let page = HtmlOverlay(source: url, esc: esc)
            #expect(store.openHtmlOverlay(session.id, pane: pane, overlay: page, sizePercent: nil) == nil)
            return page.id
        }
        #expect(!store.escapeHtmlOverlay(open(nil)))
        #expect(session.htmlOverlayVisible)
        store.closeOverlay(session.id)

        let closing = open(.close)
        #expect(!store.closeViewerOnEscape(closing))
        #expect(store.escapeHtmlOverlay(closing))
        #expect(!session.htmlOverlayActive)

        split()
        session.splitFocused = false
        let hiding = open(.hide, pane: .right)
        #expect(!store.escapeHtmlOverlay(hiding))
        session.splitFocused = true
        #expect(store.escapeHtmlOverlay(hiding))
        #expect(session.paneOverlay(.right)?.hidden == true)
        #expect(!store.escapeHtmlOverlay(hiding))
    }

    @Test(arguments: [false, true]) func onlyAPageInSightTakesCtrlTab(broad: Bool) throws {
        let url = try HtmlSource.url(#require(URL(string: "http://localhost:5001/")))
        let page = HtmlOverlay(source: url, javascript: true, ctrlTab: !broad, pageKeysFirst: broad)
        split()
        session.splitFocused = false
        #expect(store.openHtmlOverlay(session.id, pane: .left, overlay: page, sizePercent: nil) == nil)
        #expect(!store.takesCtrlTab(page.id))
        store.setHtmlLoadState(page.id, state: .loaded, error: nil)
        #expect(store.takesCtrlTab(page.id))

        session.scratchActive = true
        #expect(!store.takesCtrlTab(page.id))
        session.scratchActive = false
        #expect(store.hideHtmlOverlay(page.id))
        #expect(!store.takesCtrlTab(page.id))
        #expect(store.toggleOverlaysHidden(session.id, pane: .left) == nil)
        #expect(store.takesCtrlTab(page.id))
        #expect(store.addSession(toWorkspace: workspace.id, cwd: "/tmp") != nil)
        #expect(!store.takesCtrlTab(page.id))
    }

    @Test func escapeLeavesAViewerThatIsNotOnTop() throws {
        split()
        session.splitFocused = false
        let pane = HtmlOverlay(source: .text(path: "/tmp/r.log", line: nil))
        #expect(store.openHtmlOverlay(session.id, pane: .right, overlay: pane, sizePercent: nil) == nil)
        #expect(!store.escapeHtmlOverlay(pane.id))

        session.splitFocused = true
        session.scratchActive = true
        #expect(!store.escapeHtmlOverlay(pane.id))

        session.scratchActive = false
        #expect(store.escapeHtmlOverlay(pane.id))
        #expect(session.paneOverlay(.right) == nil)
    }
}
