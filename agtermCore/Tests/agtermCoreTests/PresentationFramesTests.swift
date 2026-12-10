import Foundation
import Testing
@testable import agtermCore

struct PresentationFramesTests {
    static let pane = PresentationPane.identity(UUID(uuidString: "11111111-2222-3333-4444-555555555555")!)
    static let status = PresentationStatus(status: .blocked, blink: true, color: "#ff8800", shape: .diamond,
                                           pane: pane, changedAt: 1_789_000_000)
    static let hud = PresentationHud(spec: HudSpec(message: "deploying", hideAfter: 10), pane: nil,
                                     generation: 4, remaining: 7.5)
    static let paneHud = PresentationHud(spec: HudSpec(message: "deploying"), pane: pane, generation: 5,
                                         remaining: nil)

    static let frames: [PresentationFrame] = [
        PresentationFrame(gen: 1, rev: 0, body: .hello(PresentationHello(
            version: 1, kinds: ["status", "hud", "notify"], mode: .mirror))),
        PresentationFrame(gen: 1, rev: 1, body: .ping),
        PresentationFrame(gen: 1, rev: 2, body: .ack),
        PresentationFrame(gen: 1, rev: 3, body: .snapshot(PresentationSnapshot(status: status, hud: hud))),
        PresentationFrame(gen: 1, rev: 4, body: .snapshot(PresentationSnapshot(status: nil, hud: nil))),
        PresentationFrame(gen: 1, rev: 5, body: .status(status)),
        PresentationFrame(gen: 1, rev: 6, body: .status(nil)),
        PresentationFrame(gen: 1, rev: 7, body: .status(PresentationStatus(
            status: .active, blink: false, color: nil, shape: nil, pane: .scratch, changedAt: nil))),
        PresentationFrame(gen: 1, rev: 8, body: .hud(hud)),
        PresentationFrame(gen: 1, rev: 9, body: .hud(nil)),
        PresentationFrame(gen: 1, rev: 11, body: .hud(paneHud)),
        PresentationFrame(gen: 1, rev: 12, body: .snapshot(PresentationSnapshot(status: nil, hud: paneHud))),
        PresentationFrame(gen: 2, rev: 10, body: .notify(PresentationNotify(
            title: "build", body: "done", pane: pane, source: "control"))),
        PresentationFrame(gen: 1, rev: 13, body: .hello(PresentationHello(
            version: 1, kinds: ["status"], mode: .presenter))),
        PresentationFrame(gen: 1, rev: 14, body: .presenterAcquire),
        PresentationFrame(gen: 1, rev: 15, body: .presenterGranted),
        PresentationFrame(gen: 1, rev: 16, body: .presenterRefused),
        PresentationFrame(gen: 1, rev: 16, body: .presenterVacant),
        PresentationFrame(gen: 1, rev: 16, body: .ended),
        PresentationFrame(gen: 1, rev: 16, body: .leadReport(PresentationLeadReport(leaders: [UUID()]))),
        PresentationFrame(gen: 1, rev: 16, body: .viewReport(PresentationViewReport(panes: [UUID()]))),
        PresentationFrame(gen: 1, rev: 16, body: .heldPanes(PresentationHeldPanes([UUID(), UUID()]))),
        PresentationFrame(gen: 1, rev: 16, body: .handBack(PresentationHandBack(pane: UUID()))),
        PresentationFrame(gen: 1, rev: 17, body: .askRequest(PresentationAsk(
            PendingAsk(id: "a1", title: "deploy?", message: "to prod", buttons: [ControlAskButton(id: "y", label: "Yes", hotkey: "y")],
                       defaultID: "y", style: .gui, align: .center, width: 40),
            pane: pane, owner: 3))),
        PresentationFrame(gen: 1, rev: 18, body: .askResolve(PresentationAskAnswer(id: "a1", owner: 3, button: "y"))),
        PresentationFrame(gen: 1, rev: 19, body: .askResolve(PresentationAskAnswer(id: "a1", owner: 3, button: nil))),
        PresentationFrame(gen: 1, rev: 20, body: .askRejected(PresentationAskRef(id: "a1", owner: 3))),
        PresentationFrame(gen: 1, rev: 21, body: .askDismiss(PresentationAskRef(id: "a1", owner: 3))),
        PresentationFrame(gen: 1, rev: 22, body: .overlayRequest(PresentationOverlay(
            job: "j1", pane: pane, sizePercent: 60, backgroundColor: "#102030", follow: true, wait: true))),
        PresentationFrame(gen: 1, rev: 23, body: .overlayRequest(PresentationOverlay(
            job: "j1", pane: nil, sizePercent: nil, backgroundColor: nil, follow: false, wait: false))),
        PresentationFrame(gen: 1, rev: 24, body: .overlayRejected(PresentationOverlayChange(job: "j1"))),
        PresentationFrame(gen: 1, rev: 25, body: .overlayClose(PresentationOverlayChange(job: "j1"))),
        PresentationFrame(gen: 1, rev: 26, body: .overlayResize(PresentationOverlayChange(job: "j1", sizePercent: 40))),
        PresentationFrame(gen: 1, rev: 27, body: .overlayClosed(PresentationOverlayChange(job: "j1"))),
        PresentationFrame(gen: 1, rev: 28, body: .context("PR #517")),
        PresentationFrame(gen: 1, rev: 29, body: .context(nil)),
        PresentationFrame(gen: 1, rev: 30, body: .snapshot(PresentationSnapshot(status: nil, hud: nil, context: "PR #517"))),
        PresentationFrame(gen: 1, rev: 30, body: .info(PresentationInfo(source: "**3** agents", markdown: true, hideAfter: 30))),
        PresentationFrame(gen: 1, rev: 30, body: .info(nil)),
        PresentationFrame(gen: 1, rev: 30, body: .snapshot(PresentationSnapshot(
            status: nil, hud: nil, info: PresentationInfo(source: "idle", markdown: false, hideAfter: 0)))),
        PresentationFrame(gen: 1, rev: 31, body: .sound(PresentationSound(name: "Glass"))),
        PresentationFrame(gen: 1, rev: 32, body: .sound(PresentationSound(name: nil))),
        PresentationFrame(gen: 1, rev: 33, body: .askRequest(PresentationAsk(
            PendingAsk(id: "a2", title: "pick", buttons: [ControlAskButton(id: "ok", label: "OK")],
                       form: .choices(AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A")], multiple: true, other: "Other"))),
            pane: nil, owner: 3))),
        PresentationFrame(gen: 1, rev: 34, body: .askResolve(PresentationAskAnswer(id: "a2", owner: 3, button: "ok", text: " mine ",
                                                                                   selected: ["a"]))),
        PresentationFrame(gen: 1, rev: 34, body: .pickRequest(PresentationPick(
            PendingPick(id: "k1", items: [ControlPickItem(id: "a", label: "A", subtitle: "s")], prompt: "p", query: "q",
                        allowCustom: true, selection: "a"), owner: 3, follow: true))),
        PresentationFrame(gen: 1, rev: 34, body: .pickResolve(PresentationPickAnswer(id: "k1", owner: 3, item: "a"))),
        PresentationFrame(gen: 1, rev: 34, body: .pickResolve(PresentationPickAnswer(id: "k1", owner: 3, query: "typed"))),
        PresentationFrame(gen: 1, rev: 34, body: .pickResolve(PresentationPickAnswer(id: "k1", owner: 3))),
        PresentationFrame(gen: 1, rev: 34, body: .pickRejected(PresentationPickRef(id: "k1", owner: 3))),
        PresentationFrame(gen: 1, rev: 34, body: .pickDismiss(PresentationPickRef(id: "k1", owner: 3))),
        PresentationFrame(gen: 1, rev: 35, body: .pageRequest(PresentationPage(
            page: "p1", token: "t1", source: .url("https://example.com/review/42?token=abc&x=1#top"), identity: "https://example.com",
            chromeless: false, javascript: true, navigation: true, browse: false, persistent: true, backgroundColor: nil,
            pane: nil, sizePercent: 80, follow: true))),
        PresentationFrame(gen: 1, rev: 36, body: .pageRequest(PresentationPage(
            page: "p2", token: "t2", source: .file(path: "/Users/u/docs/index.html", grantRoot: "/Users/u/docs"), identity: "index.html",
            chromeless: true, javascript: true, navigation: false, browse: false, persistent: false, backgroundColor: "#102030",
            pane: pane, sizePercent: nil, follow: false))),
        PresentationFrame(gen: 1, rev: 37, body: .pageRequest(PresentationPage(
            page: "p3", token: "t3", source: .file(path: "/tmp/r.html", grantRoot: nil), identity: "r.html",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: nil, follow: false))),
        PresentationFrame(gen: 1, rev: 38, body: .pageRejected(PresentationPageChange(page: "p1", reason: "slot taken"))),
        PresentationFrame(gen: 1, rev: 39, body: .pageClose(PresentationPageChange(page: "p1"))),
        PresentationFrame(gen: 1, rev: 40, body: .pageClosed(PresentationPageChange(page: "p1"))),
        PresentationFrame(gen: 1, rev: 41, body: .pageCommand(PresentationPageCommand(page: "p1", seq: 7, action: .resize, sizePercent: 50))),
        PresentationFrame(gen: 1, rev: 42, body: .pageCommand(PresentationPageCommand(page: "p1", seq: 8, action: .reloadCurrent))),
        PresentationFrame(gen: 1, rev: 43, body: .pageState(PresentationPageState(
            page: "p1", title: "Review", address: "/Users/u/docs/b.html", load: .loaded, error: nil, canGoBack: true,
            canGoForward: false, hidden: true, appliedSeq: 8))),
        PresentationFrame(gen: 1, rev: 44, body: .overlayRequest(PresentationOverlay(
            job: "j2", pane: nil, sizePercent: 60, points: OverlayPointSize(width: 640, height: 240), backgroundColor: nil,
            follow: false, wait: false))),
        PresentationFrame(gen: 1, rev: 45, body: .overlayResize(PresentationOverlayChange(
            job: "j2", sizePercent: 60, points: OverlayPointSize(height: 300)))),
        PresentationFrame(gen: 1, rev: 46, body: .pageRequest(PresentationPage(
            page: "p4", token: "t4", source: .url("https://example.com/"), identity: "https://example.com",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: 70, points: OverlayPointSize(width: 900), follow: false))),
        PresentationFrame(gen: 1, rev: 47, body: .pageCommand(PresentationPageCommand(
            page: "p4", seq: 9, action: .resize, sizePercent: 70, points: OverlayPointSize(width: 800, height: 400)))),
        PresentationFrame(gen: 1, rev: 48, body: .pageRequest(PresentationPage(
            page: "p5", token: "t5", source: .image(path: "/tmp/shot.png", width: 1600, height: 900), identity: "shot.png",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: nil, follow: false))),
        PresentationFrame(gen: 1, rev: 49, body: .pageRequest(PresentationPage(
            page: "p6", token: "t6", source: .markdown(path: "/tmp/notes/README.md"), identity: "README.md",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: pane, sizePercent: nil, follow: true))),
        PresentationFrame(gen: 1, rev: 50, body: .pageRequest(PresentationPage(
            page: "p7", token: "t7", source: .text(path: "/tmp/src/main.go", line: 42), identity: "main.go",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: 60, follow: false))),
        PresentationFrame(gen: 1, rev: 51, body: .pageRequest(PresentationPage(
            page: "p8", token: "t8", source: .document(path: "/tmp/agdoc/pr.html"), identity: "pr.html",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: 95, follow: false))),
        PresentationFrame(gen: 1, rev: 56, body: .pageRequest(PresentationPage(
            page: "p11", token: "t11", source: .pdf(path: "/tmp/docs/spec.pdf"), identity: "spec.pdf",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: 95, follow: false))),
        PresentationFrame(gen: 1, rev: 54, body: .pageRequest(PresentationPage(
            page: "p9", token: "t9", source: .markdown(path: "/tmp/notes/README.md"), identity: "README.md",
            chromeless: false, javascript: false, navigation: true, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: 95, follow: false,
            markdownLinks: MarkdownLinkGrant(path: "/tmp/notes/README.md", root: "/tmp/notes")))),
        PresentationFrame(gen: 1, rev: 52, body: .linkClick(PresentationLinkClick(
            raw: "src/main.py:42", pane: UUID(), mode: .overlay75))),
        PresentationFrame(gen: 1, rev: 53, body: .linkRefused(PresentationLinkRefusal(reason: .notFound))),
        PresentationFrame(gen: 1, rev: 55, body: .pageRequest(PresentationPage(
            page: "p10", token: "t10", source: .text(path: "/tmp/app.log", line: nil), identity: "app.log",
            chromeless: false, javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: 95, follow: false, textLog: TextLog(tail: 200, follow: true),
            textSeed: PresentationTextState(following: false, query: "error", revision: 3, wrap: true)))),
        PresentationFrame(gen: 1, rev: 59, body: .pageRequest(PresentationPage(
            page: "p11", token: "t11", source: .file(path: "/tmp/drop.html", grantRoot: nil), identity: "drop.html",
            chromeless: false, javascript: true, navigation: false, browse: false, persistent: false, backgroundColor: nil,
            pane: nil, sizePercent: nil, follow: false, acceptFiles: true))),
        PresentationFrame(gen: 1, rev: 56, body: .pageCommand(PresentationPageCommand(page: "p10", seq: 1, action: .follow, toggle: .toggle))),
        PresentationFrame(gen: 1, rev: 57, body: .pageCommand(PresentationPageCommand(page: "p10", seq: 2, action: .search, query: "timeout"))),
        PresentationFrame(gen: 1, rev: 58, body: .pageCommand(PresentationPageCommand(page: "p10", seq: 3, action: .changes, step: .prev))),
        PresentationFrame(gen: 1, rev: 59, body: .pageState(PresentationPageState(
            page: "p10", title: nil, address: "/tmp/app.log", load: .loaded, error: nil, canGoBack: false, canGoForward: false,
            hidden: false, appliedSeq: 3, text: PresentationTextState(
                following: true, log: TextLogReport(lines: 200, clipped: true), query: "timeout", revision: 4, matches: 7,
                current: 2, wrap: false, changes: TextChanges(count: 5, current: 1))))),
        PresentationFrame(gen: 1, rev: 60, body: .pageResult(PresentationPageResult(
            page: "p10", seq: 2, ok: true, text: "2 of 7", state: PresentationTextState(query: "timeout", revision: 4, matches: 7, current: 2)))),
        PresentationFrame(gen: 1, rev: 61, body: .pageResult(PresentationPageResult(page: "p10", seq: 3, ok: false, error: "no query"))),
        PresentationFrame(gen: 1, rev: 62, body: .pageCommand(PresentationPageCommand(page: "p10", seq: 4, action: .files, file: "src/b.go"))),
        PresentationFrame(gen: 1, rev: 63, body: .pageResult(PresentationPageResult(
            page: "p10", seq: 4, ok: true, text: "2 of 4: src/b.go",
            state: PresentationTextState(revision: 4, files: TextFiles(count: 4, current: 2, path: "src/b.go"))))),
        PresentationFrame(gen: 1, rev: 64, body: .pageCommand(PresentationPageCommand(page: "p10", seq: 5, action: .expand, toggle: .on))),
        PresentationFrame(gen: 1, rev: 65, body: .pageResult(PresentationPageResult(
            page: "p10", seq: 5, ok: true, text: "expanded", state: PresentationTextState(revision: 4, expand: true)))),
    ]

    @Test func aTextStateFromAPresenterWithoutExpandDecodesWithNone() throws {
        let line = #"{"kind":"page.result","gen":1,"rev":1,"page":{"page":"p1","seq":1,"ok":true,"state":{"revision":0,"wrap":true}}}"#
        guard case .pageResult(let result) = try PresentationCodec.decode(Data(line.utf8)).body else { throw DecodedOtherKind() }

        #expect(result.state?.expand == nil)
        #expect(result.state?.wrap == true)
    }

    @Test(arguments: [
        #"{"kind":"overlay.request","gen":1,"rev":1,"overlay":{"job":"j1","sizePercent":60,"follow":false,"wait":false}}"#,
        #"{"kind":"overlay.resize","gen":1,"rev":1,"overlay":{"job":"j1","sizePercent":40}}"#,
        #"{"kind":"page.request","gen":1,"rev":1,"page":{"page":"p1","token":"t1","source":{"url":{"_0":"https://example.com/"}},"#
            + #""identity":"https://example.com","chromeless":false,"javascript":false,"navigation":false,"browse":false,"#
            + #""persistent":false,"sizePercent":70,"follow":false}}"#,
        #"{"kind":"page.command","gen":1,"rev":1,"page":{"page":"p1","seq":2,"action":"resize","sizePercent":50}}"#,
    ])
    func aSizedFrameFromAnOriginWithoutPointSizesDecodesWithNone(_ text: String) throws {
        let points: OverlayPointSize
        switch try PresentationCodec.decode(Data(text.utf8)).body {
        case .overlayRequest(let overlay): points = overlay.points
        case .overlayResize(let change): points = change.points
        case .pageRequest(let page): points = page.points
        case .pageCommand(let command): points = command.points
        default: throw DecodedOtherKind()
        }

        #expect(points.isEmpty)
    }

    private struct DecodedOtherKind: Error {}

    @Test func aChoiceRequestFromAnOriginWithoutTheOtherRowDecodesWithNone() throws {
        let choices = try JSONDecoder().decode(AskChoiceForm.self, from: Data(#"{"choices":[{"id":"a","label":"A"}],"multiple":false,"checked":[]}"#.utf8))

        #expect(choices == AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A")]))
        #expect(choices.other == nil)
    }

    @Test(arguments: frames)
    func everyFrameSurvivesARoundTrip(_ frame: PresentationFrame) throws {
        let line = try PresentationCodec.encode(frame)

        #expect(line.last == UInt8(ascii: "\n"))
        #expect(!line.dropLast().contains(UInt8(ascii: "\n")))
        #expect(try PresentationCodec.decode(line.dropLast()) == frame)
    }

    @Test func aMarkdownPageFromAnOriginWithoutLinkGrantsDecodesWithNone() throws {
        let text = #"{"kind":"page.request","gen":1,"rev":1,"page":{"page":"p1","token":"t1","source":{"markdown":{"path":"/tmp/a.md"}},"#
            + #""identity":"a.md","chromeless":false,"javascript":false,"navigation":true,"browse":false,"#
            + #""persistent":false,"follow":false}}"#
        guard case .pageRequest(let page) = try PresentationCodec.decode(Data(text.utf8)).body else { throw DecodedOtherKind() }

        #expect(page.markdownLinks == nil)
    }

    @Test func aPageWithoutALinkGrantSendsNoGrantKey() throws {
        let page = PresentationPage(page: "p1", token: "t1", source: .markdown(path: "/tmp/a.md"), identity: "a.md", chromeless: false,
                                    javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
                                    pane: nil, sizePercent: nil, follow: false)
        var linked = page
        linked.markdownLinks = MarkdownLinkGrant(path: "/tmp/a.md", root: "/tmp")

        let plain = String(decoding: try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .pageRequest(page))), as: UTF8.self)
        let granted = String(decoding: try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .pageRequest(linked))), as: UTF8.self)
        #expect(!plain.contains("markdownLinks"))
        #expect(granted.contains(#""markdownLinks":{"#))
    }

    @Test func aGrantedPageDecodesUnderThePageShapeWithoutAGrant() throws {
        let page = PresentationPage(page: "p1", token: "t1", source: .markdown(path: "/tmp/a.md"), identity: "a.md", chromeless: false,
                                    javascript: false, navigation: true, browse: false, persistent: false, backgroundColor: nil,
                                    pane: nil, sizePercent: 95, follow: false, markdownLinks: MarkdownLinkGrant(path: "/tmp/a.md", root: "/tmp"))

        let legacy = try JSONDecoder().decode(PageWithoutGrant.self, from: JSONEncoder().encode(page))

        #expect(legacy.page == "p1" && legacy.source == .markdown(path: "/tmp/a.md") && legacy.navigation && legacy.sizePercent == 95)
    }

    private struct PageWithoutGrant: Decodable {
        let page: String
        let token: String
        let source: PresentationPageSource
        let identity: String
        let chromeless: Bool
        let javascript: Bool
        let navigation: Bool
        let browse: Bool
        let persistent: Bool
        let backgroundColor: String?
        let pane: PresentationPane?
        let sizePercent: Int?
        let width: Int?
        let height: Int?
        let follow: Bool
    }

    @Test func aResizeCarriesMergeOnlyWhenAsked() throws {
        let plain = PresentationFrame(gen: 1, rev: 1, body: .pageCommand(PresentationPageCommand(
            page: "p1", seq: 2, action: .resize, sizePercent: 95, points: OverlayPointSize(width: 600))))
        let merged = PresentationFrame(gen: 1, rev: 2, body: .pageCommand(PresentationPageCommand(
            page: "p1", seq: 3, action: .resize, sizePercent: 95, points: OverlayPointSize(height: 300), merge: true)))

        let line = try PresentationCodec.encode(plain)

        #expect(!String(decoding: line, as: UTF8.self).contains("merge"))
        #expect(try PresentationCodec.decode(line.dropLast()) == plain)
        #expect(try PresentationCodec.decode(try PresentationCodec.encode(merged).dropLast()) == merged)
    }

    @Test func pageStateBoundsThePagesOwnStrings() throws {
        let long = String(repeating: "x", count: 100_000)
        let state = PresentationPageState(page: "p1", title: long, address: long, load: .failed, error: long, canGoBack: false,
                                          canGoForward: false, hidden: false, appliedSeq: 0)

        #expect(state.title?.count == PresentationPageState.maxTitle)
        #expect(state.address?.count == PresentationPageState.maxAddress)
        #expect(state.error?.count == PresentationPageState.maxError)
        #expect(try PresentationCodec.encode(PresentationFrame(gen: .max, rev: .max, body: .pageState(state))).count
            < PresentationCodec.maxFrameBytes)
    }

    @Test(arguments: [7, nil] as [Int?])
    func everyHandOverAndReplyCarriesItsOfferAndOneWithoutItSendsNoKey(offer: Int?) throws {
        let ask = PendingAsk(id: "a", title: "t", buttons: [ControlAskButton(id: "y", label: "Y")])
        var page = PresentationPage(page: "p1", token: "t", source: .url("http://h/"), identity: "i", chromeless: false,
                                    javascript: false, navigation: false, browse: false, persistent: false,
                                    backgroundColor: nil, pane: nil, sizePercent: nil, follow: false)
        page.offer = offer
        let bodies: [PresentationFrame.Body] = [
            .askRequest(PresentationAsk(ask, pane: nil, owner: 1, offer: offer)),
            .askResolve(PresentationAskAnswer(id: "a", owner: 1, button: "y", offer: offer)),
            .askRejected(PresentationAskRef(id: "a", owner: 1, offer: offer)),
            .pickRequest(PresentationPick(PendingPick(id: "p", items: [ControlPickItem(id: "a", label: "A")]), owner: 1, offer: offer)),
            .pickResolve(PresentationPickAnswer(id: "p", owner: 1, item: "a", offer: offer)),
            .pickRejected(PresentationPickRef(id: "p", owner: 1, offer: offer)),
            .pageRequest(page),
            .pageClosed(PresentationPageChange(page: "p1", offer: offer)),
            .pageRejected(PresentationPageChange(page: "p1", reason: "slot taken", offer: offer)),
            .pageState(PresentationPageState(page: "p1", title: nil, address: nil, load: .loaded, error: nil, canGoBack: false,
                                             canGoForward: false, hidden: false, appliedSeq: 0, offer: offer)),
            .pageResult(PresentationPageResult(page: "p1", seq: 1, ok: true, offer: offer)),
        ]

        for body in bodies {
            let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: body))
            #expect(try PresentationCodec.decode(line.dropLast()).body == body)
            #expect(String(decoding: line, as: UTF8.self).contains(#""offer""#) == (offer != nil))
        }
    }

    @Test func textFieldsFromAnOlderPeerDecodeAsAbsent() throws {
        let request = #"{"kind":"page.request","gen":1,"rev":1,"page":{"page":"p1","token":"t1","source":{"text":{"path":"/tmp/a.log"}},"#
            + #""identity":"a.log","chromeless":false,"javascript":false,"navigation":false,"browse":false,"#
            + #""persistent":false,"follow":false}}"#
        let state = #"{"kind":"page.state","gen":1,"rev":2,"page":{"page":"p1","load":"loaded","canGoBack":false,"#
            + #""canGoForward":false,"hidden":false,"appliedSeq":0}}"#
        let command = #"{"kind":"page.command","gen":1,"rev":3,"page":{"page":"p1","seq":1,"action":"hide"}}"#

        guard case .pageRequest(let page) = try PresentationCodec.decode(Data(request.utf8)).body,
              case .pageState(let decoded) = try PresentationCodec.decode(Data(state.utf8)).body,
              case .pageCommand(let hide) = try PresentationCodec.decode(Data(command.utf8)).body else { throw DecodedOtherKind() }

        #expect(page.textLog == nil && page.textSeed == nil)
        #expect(decoded.text == nil)
        #expect(hide.toggle == nil && hide.query == nil && hide.step == nil)
    }

    @Test func aPlainPageSendsNoTextKeys() throws {
        let page = PresentationPage(page: "p1", token: "t1", source: .text(path: "/tmp/a.go", line: 3), identity: "a.go", chromeless: false,
                                    javascript: false, navigation: false, browse: false, persistent: false, backgroundColor: nil,
                                    pane: nil, sizePercent: nil, follow: false)
        let state = PresentationPageState(page: "p1", title: nil, address: nil, load: .loaded, error: nil, canGoBack: false,
                                          canGoForward: false, hidden: false, appliedSeq: 0)

        let request = String(decoding: try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .pageRequest(page))), as: UTF8.self)
        let report = String(decoding: try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 2, body: .pageState(state))), as: UTF8.self)

        #expect(!request.contains("textLog") && !request.contains("textSeed") && !request.contains("acceptFiles"))
        #expect(!report.contains(#""text""#))
    }

    @Test func aTextActionIsNotDecodableAsAnOlderAction() {
        let line = Data(#"{"kind":"page.command","gen":1,"rev":1,"page":{"page":"p1","seq":1,"action":"rewind"}}"#.utf8)

        #expect(throws: (any Error).self) { try PresentationCodec.decode(line) }
    }

    @Test func onlyTheTextActionsAnswerWithAResult() {
        let answering = Set([PresentationPageAction.follow, .search, .wrap, .expand, .changes])

        for action in [PresentationPageAction.hide, .show, .reloadOriginal, .reloadCurrent, .back, .forward, .browser, .resize,
                       .follow, .search, .wrap, .expand, .changes] {
            #expect(action.answersWithResult == answering.contains(action))
        }
    }

    @Test func toggleModesTravelAsTheirWireSpellings() throws {
        let encoded = try JSONEncoder().encode([ControlToggleMode.on, .off, .toggle])

        #expect(String(decoding: encoded, as: UTF8.self) == #"["on","off","toggle"]"#)
    }

    @Test func textStateAndResultBoundTheirStrings() throws {
        let long = String(repeating: "q", count: 100_000)
        let state = PresentationTextState(query: long, revision: 1)
        let result = PresentationPageResult(page: "p1", seq: 1, ok: false, text: long, error: long, state: state)

        #expect(state.query?.count == TextSearch.maxQuery)
        #expect(result.text?.count == PresentationPageResult.maxText)
        #expect(result.error?.count == PresentationPageResult.maxText)
        #expect(try PresentationCodec.encode(PresentationFrame(gen: .max, rev: .max, body: .pageResult(result))).count
            < PresentationCodec.maxFrameBytes)
    }

    @Test func aLinkClickWithAnUnknownModeDecodesAsOverlay() throws {
        let line = Data(#"{"kind":"link.click","gen":1,"rev":2,"link":{"raw":"/a.md","pane":"6F9619FF-8B86-D011-B42D-00C04FC964FF","mode":"overlay33"}}"#.utf8)

        let frame = try PresentationCodec.decode(line)

        guard case .linkClick(let click) = frame.body else {
            Issue.record("not a link click: \(frame.body)")
            return
        }
        #expect(click.mode == .overlay)
        #expect(click.raw == "/a.md")
    }

    @Test func aLinkRefusalWithAnUnknownReasonDecodesAsNotOpened() throws {
        let line = Data(#"{"kind":"link.refused","gen":1,"rev":2,"link":{"reason":"futureReason"}}"#.utf8)

        #expect(try PresentationCodec.decode(line).body == .linkRefused(PresentationLinkRefusal(reason: .notOpened)))
    }

    @Test @MainActor func aMessageFrameCarriesPaneSenderAndIDButNoBody() throws {
        let message = PresentationMessage(pane: UUID(), from: "S:P", messageID: UUID())
        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 2, body: .message(message)))

        #expect(String(decoding: line, as: UTF8.self).contains(#""kind":"message""#))
        #expect(!String(decoding: line, as: UTF8.self).contains("body"))
        #expect(try PresentationCodec.decode(line.dropLast()).body == .message(message))
        #expect(PresentationHub.supportedKinds.contains("message"))
    }

    @Test @MainActor func aMailFrameAndSnapshotCarryCountsAsAnObjectKeyedByPane() throws {
        let pane = UUID()
        let mail = PresentationMail(panes: [pane.uuidString: 3])
        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 2, body: .mail(mail)))
        let snapshot = PresentationSnapshot(status: nil, hud: nil, mail: PresentationMail(panes: [:]))
        let snapshotLine = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .snapshot(snapshot)))

        #expect(String(decoding: line, as: UTF8.self).contains(#""mail":{"panes":{"\#(pane.uuidString)":3}}"#))
        #expect(try PresentationCodec.decode(line.dropLast()).body == .mail(mail))
        #expect(try PresentationCodec.decode(snapshotLine.dropLast()).body == .snapshot(snapshot))
        #expect(PresentationHub.supportedKinds.contains("mail"))
    }

    @Test func aSnapshotFromAnOriginWithoutMailDecodesWithNone() throws {
        let line = Data(#"{"kind":"snapshot","gen":1,"rev":1,"snapshot":{"context":"PR #517"}}"#.utf8)

        let frame = try PresentationCodec.decode(line)

        guard case .snapshot(let snapshot) = frame.body else { Issue.record("not a snapshot"); return }
        #expect(snapshot.mail == nil)
    }

    @Test @MainActor func aCompanionsFrameAndSnapshotCarryTheMembersInOrderWithTheirKinds() throws {
        let terminal = UUID()
        let page = UUID()
        let companions = PresentationCompanions(members: [PresentationCompanions.Member(id: page, kind: .page),
                                                          PresentationCompanions.Member(id: terminal, kind: .terminal)])
        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 2, body: .companions(companions)))
        let snapshot = PresentationSnapshot(status: nil, hud: nil, companions: PresentationCompanions(members: []))
        let snapshotLine = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .snapshot(snapshot)))

        let text = String(decoding: line, as: UTF8.self)
        #expect(text.contains(#""kind":"companions""#))
        #expect(text.contains(#"{"id":"\#(page.uuidString)","kind":"page"}"#))
        #expect(try PresentationCodec.decode(line.dropLast()).body == .companions(companions))
        #expect(try PresentationCodec.decode(snapshotLine.dropLast()).body == .snapshot(snapshot))
        #expect(PresentationHub.supportedKinds.contains(PresentationHub.companionsKind))
    }

    @Test func aSnapshotFromAnOriginWithoutCompanionsDecodesWithNone() throws {
        let line = Data(#"{"kind":"snapshot","gen":1,"rev":1,"snapshot":{"context":"PR #517"}}"#.utf8)

        let frame = try PresentationCodec.decode(line)

        guard case .snapshot(let snapshot) = frame.body else { Issue.record("not a snapshot"); return }
        #expect(snapshot.companions == nil)
    }

    @Test @MainActor func aProgressFrameAndSnapshotCarryThePaneStateAndRemainingLifetime() throws {
        let pane = UUID()
        let set = PresentationProgress(pane: pane, state: "set", percent: 42, remaining: 15)
        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 2, body: .progress(set)))
        let snapshot = PresentationSnapshot(status: nil, hud: nil,
                                            progress: [set, PresentationProgress(pane: UUID(), state: "pause", percent: nil, remaining: 3)])
        let snapshotLine = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .snapshot(snapshot)))
        let clear = PresentationProgress(pane: pane, state: nil, percent: nil, remaining: 0)
        let clearLine = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 3, body: .progress(clear)))

        #expect(String(decoding: line, as: UTF8.self).contains(#""kind":"progress""#))
        #expect(try PresentationCodec.decode(line.dropLast()).body == .progress(set))
        #expect(try PresentationCodec.decode(snapshotLine.dropLast()).body == .snapshot(snapshot))
        #expect(try PresentationCodec.decode(clearLine.dropLast()).body == .progress(clear))
        #expect(PresentationHub.supportedKinds.contains(PresentationHub.progressKind))
    }

    @Test @MainActor func aJobProgressFrameRoundTripsUnderItsOwnKind() throws {
        let progress = PresentationJobProgress(job: "j-1", state: "set", percent: 42, remaining: 15)
        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 2, body: .jobProgress(progress)))

        #expect(String(decoding: line, as: UTF8.self).contains(#""kind":"job.progress""#))
        #expect(try PresentationCodec.decode(line.dropLast()).body == .jobProgress(progress))
        #expect(PresentationHub.supportedKinds.contains(PresentationHub.jobProgressKind))
    }

    @Test func aProgressFrameWithAStateThisBuildDoesNotKnowStillDecodes() throws {
        let pane = UUID()
        let line = Data(#"{"kind":"progress","gen":1,"rev":2,"progress":{"pane":"\#(pane.uuidString)","state":"warning","remaining":9}}"#.utf8)

        let frame = try PresentationCodec.decode(line)

        #expect(frame.body == .progress(PresentationProgress(pane: pane, state: "warning", percent: nil, remaining: 9)))
    }

    @Test func aSnapshotFromAnOriginWithoutProgressDecodesWithNone() throws {
        let line = Data(#"{"kind":"snapshot","gen":1,"rev":1,"snapshot":{"context":"PR #517"}}"#.utf8)

        let frame = try PresentationCodec.decode(line)

        guard case .snapshot(let snapshot) = frame.body else { Issue.record("not a snapshot"); return }
        #expect(snapshot.progress == nil)
    }

    @Test func anUnknownKindDecodesToUnknownAndKeepsItsOrdering() throws {
        let line = Data(#"{"kind":"future.kind","gen":3,"rev":12,"job":"abc"}"#.utf8)

        #expect(try PresentationCodec.decode(line) == PresentationFrame(gen: 3, rev: 12,
                                                                        body: .unknown("future.kind")))
    }

    @Test func aSnapshotFromAnOriginWithoutContextDecodesWithNone() throws {
        let line = Data(#"{"kind":"snapshot","gen":1,"rev":1,"snapshot":{}}"#.utf8)

        #expect(try PresentationCodec.decode(line) == PresentationFrame(
            gen: 1, rev: 1, body: .snapshot(PresentationSnapshot(status: nil, hud: nil, context: nil))))
    }

    @Test func aSnapshotFromAnOriginWithoutInfoDecodesWithNone() throws {
        let line = Data(#"{"kind":"snapshot","gen":1,"rev":1,"snapshot":{"context":"PR #517"}}"#.utf8)

        let frame = try PresentationCodec.decode(line)

        guard case .snapshot(let snapshot) = frame.body else { Issue.record("not a snapshot"); return }
        #expect(snapshot.info == nil)
    }

    @Test func anOversizeLineIsRefusedBeforeDecoding() {
        let line = Data(repeating: UInt8(ascii: "x"), count: PresentationCodec.maxFrameBytes + 1)

        #expect(throws: PresentationCodec.FrameError.oversize(line.count)) {
            try PresentationCodec.decode(line)
        }
    }

    @Test func aMarkdownHudWithItsFontSizeSurvivesAFrame() throws {
        let hud = PresentationHud(spec: HudSpec(message: "# Tasks\n\n- build", markdown: true, fontSize: 18),
                                  pane: nil, generation: 2, remaining: nil)
        let frame = PresentationFrame(gen: 1, rev: 3, body: .hud(hud))

        let line = try PresentationCodec.encode(frame)

        #expect(try PresentationCodec.decode(line.dropLast()) == frame)
    }

    @Test func theLargestMarkdownHudFitsAFrame() throws {
        let message = String(repeating: "\u{1F600}", count: HudSpec.maxMarkdownLength)
        let hud = PresentationHud(spec: HudSpec(message: message, detail: String(repeating: "\u{1F600}", count: HudSpec.maxTextLength),
                                                markdown: true), pane: nil, generation: 1, remaining: nil)

        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .hud(hud)))

        #expect(line.count <= PresentationCodec.maxFrameBytes)
    }

    @Test func aPendingBatchWithAChunkOutOfOrderYieldsNothing() throws {
        let chunks = try PresentationPendingBatch.chunks([.notify(PresentationNotify(title: "t", body: String(repeating: "y", count: 150 * 1024),
                                                                                    pane: nil, source: "osc"))])
        var batch = PresentationPendingBatch()
        batch.add(chunks[1])
        batch.add(chunks[0])

        #expect(throws: PresentationPendingBatch.Failure.outOfOrder(1)) { try batch.commit() }
        #expect(try batch.commit().isEmpty)
    }

    @Test func aForwardedPageSourceSurvivesAFrame() throws {
        let page = PresentationPage(page: UUID().uuidString, token: "t", source: .forwarded("https://localhost:8443/app"),
                                    identity: "localhost:8443", chromeless: false, javascript: true, navigation: false,
                                    browse: false, persistent: false, backgroundColor: nil, pane: nil, sizePercent: nil,
                                    follow: false)
        let line = try PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .pageRequest(page)))

        #expect(try PresentationCodec.decode(line.dropLast()).body == .pageRequest(page))
        #expect(!PresentationPageSource.forwarded("http://localhost/").usesChannel)
        #expect(!PresentationPageSource.forwarded("http://localhost/").isContent)
    }

    @Test func aFrameThatWouldEncodeOversizeIsRefused() {
        let body = String(repeating: "x", count: PresentationCodec.maxFrameBytes)
        let frame = PresentationFrame(gen: 1, rev: 1, body: .notify(PresentationNotify(
            title: "t", body: body, pane: nil, source: "control")))

        #expect(throws: PresentationCodec.FrameError.self) { try PresentationCodec.encode(frame) }
    }

    @Test(arguments: ["not json", #"{"gen":1,"rev":1}"#, #"{"kind":"status","rev":1}"#,
                      #"{"kind":"hello","gen":1,"rev":1}"#])
    func aMalformedLineReportsWhatWasWrong(_ text: String) {
        #expect {
            try PresentationCodec.decode(Data(text.utf8))
        } throws: { error in
            guard case PresentationCodec.FrameError.malformed(let detail) = error else { return false }
            return !detail.isEmpty
        }
    }

    @Test(arguments: [(1, 1, 1), (1, 3, 1), (3, 1, 1), (2, 5, 2)])
    func negotiationPicksTheLowerVersion(_ ours: Int, _ theirs: Int, _ expected: Int) {
        #expect(PresentationCodec.negotiatedVersion(ours: ours, theirs: theirs) == expected)
    }

    @Test(arguments: [0, -1])
    func aPeerBelowVersionOneCannotBeNegotiated(_ theirs: Int) {
        #expect(PresentationCodec.negotiatedVersion(ours: 1, theirs: theirs) == nil)
    }

    @Test func statusClearAndSeenRoundTrip() throws {
        let bodies: [PresentationFrame.Body] = [.statusClear(PresentationStatusClear(reason: .submit, pane: .identity(UUID()))),
                                                .statusClear(PresentationStatusClear(reason: .select)),
                                                .statusSeen(PresentationSeen(reason: .viewed))]
        for body in bodies {
            let frame = PresentationFrame(gen: 1, rev: 2, body: body)

            let line = try PresentationCodec.encode(frame)

            #expect(try PresentationCodec.decode(line.dropLast()) == frame)
        }
    }

    @Test func aClearWithAnUnknownReasonOrPaneStillDecodes() throws {
        let line = #"{"kind":"status.clear","gen":1,"rev":1,"status":{"reason":"wave","pane":"nowhere"}}"#

        guard case .statusClear(let clear) = try PresentationCodec.decode(Data(line.utf8)).body else {
            Issue.record("not a status clear")
            return
        }
        #expect(clear.reason == nil)
        #expect(clear.pane == nil)
    }

    @Test func autoResetTravelsAndAnOlderOriginsStatusLacksIt() throws {
        let status = PresentationStatus(status: .completed, blink: false, color: nil, shape: nil, pane: nil, changedAt: nil,
                                        autoReset: true)
        let decoded = try JSONDecoder().decode(PresentationStatus.self, from: JSONEncoder().encode(status))
        let older = try JSONDecoder().decode(PresentationStatus.self, from: Data(#"{"status":"completed","blink":false}"#.utf8))

        #expect(decoded.autoReset == true)
        #expect(older.autoReset == nil)
    }

    @Test func nameAndRenameFramesRoundTrip() throws {
        let bodies: [PresentationFrame.Body] = [.name("api"), .name(""), .rename(PresentationRename(id: 4, name: "api")),
                                                .renameResult(PresentationRenameResult(id: 4, name: "api")),
                                                .renameResult(PresentationRenameResult(id: 5, error: RenameError.notPresenter))]
        for body in bodies {
            let frame = PresentationFrame(gen: 1, rev: 2, body: body)

            #expect(try PresentationCodec.decode(PresentationCodec.encode(frame).dropLast()) == frame)
        }
    }

    @Test func aSnapshotCarriesTheManualNameAndAnOlderOriginsLacksIt() throws {
        let named = PresentationFrame(gen: 1, rev: 1, body: .snapshot(PresentationSnapshot(status: nil, hud: nil, name: "")))
        let older = Data(#"{"kind":"snapshot","gen":1,"rev":1,"snapshot":{}}"#.utf8)

        #expect(try PresentationCodec.decode(PresentationCodec.encode(named).dropLast()) == named)
        guard case .snapshot(let snapshot) = try PresentationCodec.decode(older).body else {
            Issue.record("not a snapshot")
            return
        }
        #expect(snapshot.name == nil)
    }
}
