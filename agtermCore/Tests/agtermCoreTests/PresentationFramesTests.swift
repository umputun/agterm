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
        PresentationFrame(gen: 1, rev: 52, body: .linkClick(PresentationLinkClick(
            raw: "report.xlsx", pane: UUID(), mode: .overlay, click: UUID(), save: true))),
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

    @Test func aLinkRefusalWithAnUnknownReasonDecodesAsNotOpened() throws {
        let line = Data(#"{"kind":"link.refused","gen":1,"rev":2,"link":{"reason":"futureReason"}}"#.utf8)

        #expect(try PresentationCodec.decode(line).body == .linkRefused(PresentationLinkRefusal(reason: .notOpened)))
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

    @Test func autoResetTravelsAndAnOlderOriginsStatusLacksIt() throws {
        let status = PresentationStatus(status: .completed, blink: false, color: nil, shape: nil, pane: nil, changedAt: nil,
                                        autoReset: true)
        let decoded = try JSONDecoder().decode(PresentationStatus.self, from: JSONEncoder().encode(status))
        let older = try JSONDecoder().decode(PresentationStatus.self, from: Data(#"{"status":"completed","blink":false}"#.utf8))

        #expect(decoded.autoReset == true)
        #expect(older.autoReset == nil)
    }
}
