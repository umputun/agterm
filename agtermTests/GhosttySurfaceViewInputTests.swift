import GhosttyKit
import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class GhosttySurfaceViewInputTests: XCTestCase {
    private var savedOpener = LinkOpener()

    private final class Followed {
        var opened: [URL] = []
        var selected: [(UUID, LinkPolicy.ClickOrigin, UUID?)] = []
        var revealed: [URL] = []
        var overlaid: [(URL, UUID, Int?)] = []
        var images: [(URL, UUID)] = []
        var markdowns: [(URL, UUID, Int?)] = []
        var texts: [LinkPolicy.TextLink] = []
        var documents: [(URL, UUID, Int?)] = []
        var pdfs: [(URL, UUID, Int?)] = []
    }

    private final class ExistsProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [(String, Bool)] = []
        let existing: Set<String>

        init(_ existing: Set<String>) { self.existing = existing }

        func check(_ path: String) -> Bool {
            lock.withLock { asked.append((path, Thread.isMainThread)) }
            return existing.contains(path)
        }

        var paths: [String] { lock.withLock { asked.map(\.0) } }
        var onMain: [Bool] { lock.withLock { asked.map(\.1) } }
    }

    private func recordLinks(mode: LinkOpenMode, overlayOpens: Bool) -> Followed {
        let followed = Followed()
        LinkOpener.shared.mode = { mode }
        LinkOpener.shared.selectSession = { followed.selected.append(($0, $1, $2)) }
        LinkOpener.shared.open = { followed.opened.append($0) }
        LinkOpener.shared.reveal = { followed.revealed.append($0) }
        LinkOpener.shared.overlay = { url, session, percent in
            followed.overlaid.append((url, session, percent))
            return overlayOpens
        }
        LinkOpener.shared.image = { url, session, done in
            followed.images.append((url, session))
            done(overlayOpens)
        }
        LinkOpener.shared.markdown = { url, session, percent, done in
            followed.markdowns.append((url, session, percent))
            done(overlayOpens)
        }
        LinkOpener.shared.text = { link, done in
            followed.texts.append(link)
            done(overlayOpens)
        }
        LinkOpener.shared.document = { url, session, percent, done in
            followed.documents.append((url, session, percent))
            done(overlayOpens)
        }
        LinkOpener.shared.pdf = { url, session, percent, done in
            followed.pdfs.append((url, session, percent))
            done(overlayOpens)
        }
        LinkOpener.shared.exists = { _ in false }
        return followed
    }

    private func bareSurface() -> GhosttySurfaceView {
        GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
    }

    func testEachSurfaceKindNamesItsLinkClickOrigin() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        pane.focusSession = session
        let scratch = bareSurface()
        scratch.watermarkSession = session
        scratch.focusSession = session
        let program = bareSurface()
        program.focusSession = session
        let hud = bareSurface()
        hud.focusSession = session
        hud.hudBodyFile = "/tmp/agterm-test-hud-body-missing"
        let quick = bareSurface()

        XCTAssertEqual(pane.linkClickOrigin, .pane(session.id))
        XCTAssertEqual(scratch.linkClickOrigin, .scratch(session.id))
        XCTAssertEqual(program.linkClickOrigin, .programOverlay)
        XCTAssertEqual(hud.linkClickOrigin, .hud)
        XCTAssertEqual(quick.linkClickOrigin, .quick)
        hud.hudBodyFile = nil
        let remote = bareSurface()
        let remoteSession = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        remote.session = remoteSession
        XCTAssertEqual(remote.linkClickOrigin, .remotePane(remoteSession.id))
    }

    func testRelativeLinksInALocalScratchResolveAgainstItsOwnCwd() {
        let store = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-scratch-link-\(UUID().uuidString)")))
        let workspace = store.addWorkspace(name: "work")
        guard let session = store.addSession(toWorkspace: workspace.id, cwd: "/tmp/main", remoteHost: "box") else {
            return XCTFail("no session")
        }
        let scratch = bareSurface()
        scratch.watermarkSession = session
        XCTAssertNil(scratch.linkClickCwd)

        session.scratchSurface = scratch
        session.scratchCwd = "/tmp/main/docs"
        XCTAssertEqual(scratch.linkClickCwd, "/tmp/main/docs")

        store.bindRemote(RemoteBinding(remoteSessionID: "r", daemonsByLocalPane: [:], presentationVersion: 1, catalogOwned: true),
                         forSession: session.id)
        session.scratchDaemon = Session.ScratchDaemon(identity: UUID(), shown: true)
        XCTAssertNil(scratch.linkClickCwd)
    }

    func testCommandClickOnAnOSC8SessionLinkSelectsItsTarget() throws {
        let id = UUID()
        let fixture = try LinkClickFixture(printing: "\\033]8;;agterm://session/\(id.uuidString)\\033\\\\example session\\033]8;;\\033\\\\")
        defer { fixture.close() }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: [.command])
        fixture.click(flags: [.command])
        fixture.wait { !followed.selected.isEmpty }
        XCTAssertEqual(followed.selected.map(\.0), [id], fixture.geometry)
        XCTAssertEqual(followed.selected.map(\.1), [fixture.surface.linkClickOrigin])
        XCTAssertEqual(followed.selected.map(\.2), [fixture.surface.linkClickPane])
        XCTAssertTrue(followed.opened.isEmpty)
    }

    func testSessionLinkIntentsPreserveThePaneAndRevealDoesNothing() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let id = UUID()
        let raw = "agterm://session/\(id.uuidString)"
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        pane.openLink(raw, intent: .reveal, source: .detected)
        XCTAssertTrue(followed.selected.isEmpty)
        XCTAssertTrue(followed.revealed.isEmpty)
        pane.openLink(raw, intent: .browser, source: .detected)
        pane.openLink(raw, intent: .normal, source: .detected)
        XCTAssertEqual(followed.selected.map(\.0), [id, id])
        XCTAssertEqual(followed.selected.map(\.1), [.pane(session.id), .pane(session.id)])
        XCTAssertEqual(followed.selected.map(\.2), [session.paneIdentity, session.paneIdentity])
        XCTAssertTrue(followed.revealed.isEmpty)
        XCTAssertTrue(followed.opened.isEmpty)
    }

    func testCommandOptionSessionLinkClicksDoNothing() throws {
        let fixture = try LinkClickFixture(printing: "\\033]8;;agterm://session/\(UUID().uuidString)\\033\\\\example session\\033]8;;\\033\\\\")
        defer { fixture.close() }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let chords: [NSEvent.ModifierFlags] = [[.command, .option], [.command, .option, .shift]]
        for flags in chords {
            fixture.move(flags: flags)
            fixture.click(flags: flags)
        }
        fixture.move(flags: [.command])
        fixture.click(flags: [.command])
        fixture.wait { !followed.selected.isEmpty }
        XCTAssertEqual(followed.selected.count, 1, fixture.geometry)
        XCTAssertTrue(followed.revealed.isEmpty)
        XCTAssertTrue(followed.opened.isEmpty)
    }

    func testAHudSessionLinkNeverSelects() {
        let hud = bareSurface()
        hud.focusSession = Session(initialCwd: NSTemporaryDirectory())
        hud.hudBodyFile = "/tmp/agterm-test-hud-body-missing"
        defer { hud.hudBodyFile = nil }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        hud.openLink("agterm://session/\(UUID().uuidString)", intent: .normal, source: .detected)
        XCTAssertTrue(followed.selected.isEmpty)
        XCTAssertTrue(followed.opened.isEmpty)
        XCTAssertTrue(followed.revealed.isEmpty)
    }

    func testAPaneImagePathShowsOverTheSessionAndRevealsWhenItCannot() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let url = URL(fileURLWithPath: "/tmp/shot.png", isDirectory: false)

        let shown = recordLinks(mode: .browser, overlayOpens: true)
        pane.openLink("/tmp/shot.png", intent: .normal, source: .detected)
        XCTAssertEqual(shown.images.map(\.0), [url])
        XCTAssertEqual(shown.images.map(\.1), [session.id])
        XCTAssertTrue(shown.revealed.isEmpty)

        let refused = recordLinks(mode: .overlay, overlayOpens: false)
        pane.openLink("/tmp/shot.png", intent: .normal, source: .detected)
        XCTAssertEqual(refused.images.count, 1)
        XCTAssertEqual(refused.revealed, [url])
    }

    private final class OpenerRuns {
        var runs: [(FileOpener, URL, GhosttySurfaceView)] = []
    }

    private func recordOpeners(regular: Bool? = true) -> OpenerRuns {
        let runs = OpenerRuns()
        let (keymap, _) = parseKeymap(#"open *.md,*.png,*.go,*.html mdview "$AGT_PATH""#)
        LinkOpener.shared.opener = { keymap.opener(forFile: $0) }
        if let regular { LinkOpener.shared.isRegularFile = { _ in regular } }
        LinkOpener.shared.runOpener = { runs.runs.append(($0, $1, $2)) }
        return runs
    }

    private func spin(until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    }

    func testOnlyADetectedNormalClickInARemotePaneOffersItsPaneForAnOpenRule() {
        let session = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        let pane = bareSurface()
        pane.session = session
        let forwarded = recordForwards(answer: nil)
        LinkOpener.shared.mode = { .browser }

        pane.openLink("/srv/notes.md", intent: .normal, source: .detected)
        pane.openLink("/srv/printed.md", intent: .normal, source: .osc8)
        pane.openLink("/srv/browser.md", intent: .browser, source: .detected)
        spin { forwarded.clicks.count == 3 }

        XCTAssertEqual(forwarded.clicks.map(\.raw), ["/srv/notes.md", "/srv/printed.md", "/srv/browser.md"])
        XCTAssertEqual(forwarded.surfaces.map { $0 === pane }, [true, false, false])
    }

    func testAPlainClickOnADetectedPreviewFileRunsTheMatchingRuleInsteadOfThePage() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners()

        pane.openLink("/tmp/notes.md", intent: .normal, source: .detected)
        spin { !runs.runs.isEmpty }

        XCTAssertEqual(runs.runs.map(\.1), [URL(fileURLWithPath: "/tmp/notes.md", isDirectory: false)])
        XCTAssertTrue(runs.runs.first?.2 === pane)
        XCTAssertEqual(runs.runs.first?.0.command.name, "*.md,*.png,*.go,*.html")
        XCTAssertTrue(followed.markdowns.isEmpty)
    }

    func testAFileThatIsNotRegularOpensTheBuiltInPageAndRunsNothing() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners(regular: false)

        pane.openLink("/tmp/notes.md", intent: .normal, source: .detected)
        spin { !followed.markdowns.isEmpty }

        XCTAssertEqual(followed.markdowns.map(\.0), [URL(fileURLWithPath: "/tmp/notes.md", isDirectory: false)])
        XCTAssertTrue(runs.runs.isEmpty)
    }

    func testARealDirectoryOrFifoNamedLikeARuleFileOpensTheBuiltInPage() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("opener-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent("dir.md", isDirectory: false)
        let fifo = folder.appendingPathComponent("pipe.md", isDirectory: false)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners(regular: nil)

        pane.openLink(directory.path, intent: .normal, source: .detected)
        pane.openLink(fifo.path, intent: .normal, source: .detected)
        spin { followed.markdowns.count == 2 }

        XCTAssertEqual(Set(followed.markdowns.map(\.0.path)), [directory.path, fifo.path])
        XCTAssertTrue(runs.runs.isEmpty)
    }

    func testAnOSC8OrChordedClickNeverRunsARule() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners()
        let file = URL(fileURLWithPath: "/tmp/notes.md", isDirectory: false)

        pane.openLink("/tmp/notes.md", intent: .normal, source: .osc8)
        pane.openLink("/tmp/notes.md", intent: .normal, source: .other)
        pane.openLink("/tmp/notes.md", intent: .reveal, source: .detected)
        pane.openLink("/tmp/notes.md", intent: .browser, source: .detected)
        spin { followed.markdowns.count == 3 && followed.revealed.count == 1 }

        XCTAssertEqual(followed.markdowns.map(\.0), [file, file, file])
        XCTAssertEqual(followed.revealed, [file])
        XCTAssertTrue(runs.runs.isEmpty)
    }

    func testAQuickTerminalOrHudClickOnAMatchingFileRevealsItAndRunsNothing() {
        let quick = bareSurface()
        let hud = bareSurface()
        hud.focusSession = Session(initialCwd: NSTemporaryDirectory())
        hud.hudBodyFile = "/tmp/agterm-test-hud-body-missing"
        defer { hud.hudBodyFile = nil }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners()
        let file = URL(fileURLWithPath: "/tmp/notes.md", isDirectory: false)

        quick.openLink("/tmp/notes.md", intent: .normal, source: .detected)
        hud.openLink("/tmp/notes.md", intent: .normal, source: .detected)
        spin { followed.revealed.count == 2 }

        XCTAssertEqual(followed.revealed, [file, file])
        XCTAssertTrue(runs.runs.isEmpty)
        XCTAssertTrue(followed.markdowns.isEmpty)
    }

    func testAFileNoRuleTakesKeepsItsBuiltInPage() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners()

        pane.openLink("/tmp/notes.txt", intent: .normal, source: .detected)
        spin { !followed.texts.isEmpty }

        XCTAssertEqual(followed.texts.map(\.url), [URL(fileURLWithPath: "/tmp/notes.txt", isDirectory: false)])
        XCTAssertTrue(runs.runs.isEmpty)
    }

    func testAPaneMarkdownPathRendersAtItsModeSizeAndRevealsWhenItCannot() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let url = URL(fileURLWithPath: "/tmp/notes.md", isDirectory: false)

        let shown = recordLinks(mode: .overlay75, overlayOpens: true)
        pane.openLink("/tmp/notes.md", intent: .normal, source: .detected)
        XCTAssertEqual(shown.markdowns.map(\.0), [url])
        XCTAssertEqual(shown.markdowns.map(\.1), [session.id])
        XCTAssertEqual(shown.markdowns.map(\.2), [75])
        XCTAssertTrue(shown.revealed.isEmpty)

        let browser = recordLinks(mode: .overlay, overlayOpens: true)
        pane.openLink("/tmp/notes.md", intent: .browser, source: .detected)
        XCTAssertEqual(browser.markdowns.map(\.2), [95])

        let refused = recordLinks(mode: .overlay, overlayOpens: false)
        pane.openLink("file:///tmp/notes.md", intent: .normal, source: .detected)
        XCTAssertEqual(refused.markdowns.count, 1)
        XCTAssertEqual(refused.revealed, [url])
    }

    func testAPaneHtmlPathOpensAtItsModeSizeAndRevealsWhenItCannot() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let url = URL(fileURLWithPath: "/tmp/pr.html", isDirectory: false)

        let shown = recordLinks(mode: .overlay75, overlayOpens: true)
        pane.openLink("/tmp/pr.html", intent: .normal, source: .detected)
        XCTAssertEqual(shown.documents.map(\.0), [url])
        XCTAssertEqual(shown.documents.map(\.1), [session.id])
        XCTAssertEqual(shown.documents.map(\.2), [75])
        XCTAssertTrue(shown.revealed.isEmpty)

        let refused = recordLinks(mode: .overlay, overlayOpens: false)
        pane.openLink("file:///tmp/pr.html", intent: .normal, source: .detected)
        XCTAssertEqual(refused.documents.count, 1)
        XCTAssertEqual(refused.revealed, [url])
    }

    func testAPanePdfPathOpensAtItsModeSizeAndRevealsWhenItCannot() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let url = URL(fileURLWithPath: "/tmp/spec.pdf", isDirectory: false)

        let shown = recordLinks(mode: .overlay75, overlayOpens: true)
        pane.openLink("/tmp/spec.pdf", intent: .normal, source: .detected)
        XCTAssertEqual(shown.pdfs.map(\.0), [url])
        XCTAssertEqual(shown.pdfs.map(\.1), [session.id])
        XCTAssertEqual(shown.pdfs.map(\.2), [75])
        XCTAssertTrue(shown.revealed.isEmpty)

        let refused = recordLinks(mode: .overlay, overlayOpens: false)
        pane.openLink("file:///tmp/spec.pdf", intent: .normal, source: .detected)
        XCTAssertEqual(refused.pdfs.count, 1)
        XCTAssertEqual(refused.revealed, [url])
    }

    func testAPaneTextPathOpensAtItsModeSizeAndRevealsWhenItCannot() {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let url = URL(fileURLWithPath: "/tmp/main.go", isDirectory: false)

        let shown = recordLinks(mode: .overlay75, overlayOpens: true)
        pane.openLink("/tmp/main.go", intent: .normal, source: .detected)
        XCTAssertEqual(shown.texts, [LinkPolicy.TextLink(url: url, line: nil, session: session.id, sizePercent: 75)])
        XCTAssertTrue(shown.revealed.isEmpty)

        let refused = recordLinks(mode: .overlay, overlayOpens: false)
        pane.openLink("file:///tmp/main.go", intent: .normal, source: .detected)
        XCTAssertEqual(refused.texts.count, 1)
        XCTAssertEqual(refused.revealed, [url])
    }

    func testARelativeLocationIsResolvedOffTheMainActorAgainstThePaneDirectory() async throws {
        let session = Session(initialCwd: "/w")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let probe = ExistsProbe(["/w/src/a.go"])
        LinkOpener.shared.exists = { probe.check($0) }

        pane.openLink("src/a.go:42:7", intent: .normal, source: .detected)

        try await waitUntil { !followed.texts.isEmpty }
        XCTAssertEqual(followed.texts, [LinkPolicy.TextLink(url: URL(fileURLWithPath: "/w/src/a.go", isDirectory: false), line: 42,
                                                            session: session.id, sizePercent: nil)])
        XCTAssertEqual(probe.paths, ["/w/src/a.go:42:7", "/w/src/a.go"])
        XCTAssertEqual(probe.onMain, [false, false])
    }

    func testALiteralColonNameWinsAndAMissingLocationKeepsItsTypedRoute() async throws {
        let session = Session(initialCwd: "/w")
        let pane = bareSurface()
        pane.session = session
        let literal = recordLinks(mode: .overlay, overlayOpens: true)
        LinkOpener.shared.exists = { $0 == "/x/a.go:42" || $0 == "/x/a.go" }
        pane.openLink("/x/a.go:42", intent: .normal, source: .detected)
        try await waitUntil { !literal.revealed.isEmpty }
        XCTAssertEqual(literal.revealed, [URL(fileURLWithPath: "/x/a.go:42", isDirectory: false)])
        XCTAssertTrue(literal.texts.isEmpty)

        let missing = recordLinks(mode: .overlay, overlayOpens: true)
        pane.openLink("/x/b.go:3", intent: .normal, source: .detected)
        pane.openLink("./c.go:3", intent: .normal, source: .detected)
        try await waitUntil { !missing.revealed.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(missing.revealed, [URL(fileURLWithPath: "/x/b.go:3", isDirectory: false)])
        XCTAssertTrue(missing.texts.isEmpty)
        XCTAssertTrue(missing.opened.isEmpty)
    }

    func testAMarkdownPathEndingASentenceOpensTheFileWithoutThePeriod() async throws {
        let session = Session(initialCwd: "/w")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let probe = ExistsProbe(["/tmp/review.md"])
        LinkOpener.shared.exists = { probe.check($0) }

        pane.openLink("/tmp/review.md.", intent: .normal, source: .detected)

        try await waitUntil { !followed.markdowns.isEmpty }
        XCTAssertEqual(followed.markdowns.map(\.0), [URL(fileURLWithPath: "/tmp/review.md", isDirectory: false)])
        XCTAssertEqual(probe.paths, ["/tmp/review.md.", "/tmp/review.md"])
        XCTAssertTrue(followed.revealed.isEmpty)

        let missing = recordLinks(mode: .overlay, overlayOpens: true)
        pane.openLink("/tmp/gone.md.", intent: .normal, source: .detected)
        try await waitUntil { !missing.revealed.isEmpty }
        XCTAssertEqual(missing.revealed, [URL(fileURLWithPath: "/tmp/gone.md.", isDirectory: false)])
        XCTAssertTrue(missing.markdowns.isEmpty)
    }

    func testShellMetacharactersInTheDirectoryAndPathStayFilesystemData() async throws {
        let session = Session(initialCwd: "/w;$(touch /tmp/agterm-pwned)`id`'q\"")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let probe = ExistsProbe([])
        LinkOpener.shared.exists = { probe.check($0) }

        pane.openLink("./a;$(rm -rf x)`id`'.go:3", intent: .normal, source: .detected)

        try await waitUntil { probe.paths.count == 2 }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.paths, ["/w;$(touch /tmp/agterm-pwned)`id`'q\"/a;$(rm -rf x)`id`'.go:3",
                                     "/w;$(touch /tmp/agterm-pwned)`id`'q\"/a;$(rm -rf x)`id`'.go"])
        XCTAssertTrue(followed.opened.isEmpty)
        XCTAssertTrue(followed.revealed.isEmpty)
        XCTAssertTrue(followed.texts.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/tmp/agterm-pwned"))
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("condition not reached") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testARevealIntentSelectsEveryLocalFileInFinderAndOpensNone() async throws {
        let session = Session(initialCwd: "/w")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        LinkOpener.shared.exists = { $0 == "/x/a.go" }
        let files = ["/tmp/a.go", "/tmp/a.png", "/tmp/r.md", "/tmp/Run.command", "/Applications/Some.app", "/tmp/a.html",
                     "/tmp/a.svg", "file:///tmp/b.go"]

        for raw in files { pane.openLink(raw, intent: .reveal, source: .detected) }
        pane.openLink("/x/a.go:3", intent: .reveal, source: .detected)
        try await waitUntil { followed.revealed.count == files.count + 1 }

        let paths = files.map { $0.replacingOccurrences(of: "file://", with: "") } + ["/x/a.go"]
        XCTAssertEqual(followed.revealed, paths.map { URL(fileURLWithPath: $0, isDirectory: false) })
        XCTAssertTrue(followed.opened.isEmpty)
        XCTAssertTrue(followed.texts.isEmpty && followed.images.isEmpty && followed.markdowns.isEmpty && followed.overlaid.isEmpty)
    }

    func testARevealIntentLeavesAWebLinkToItsRouteAndARefusedPathIgnored() throws {
        let session = Session(initialCwd: "/w")
        let pane = bareSurface()
        pane.session = session
        let web = try XCTUnwrap(URL(string: "https://example.com/pr/1"))
        let followed = recordLinks(mode: .overlay, overlayOpens: true)

        pane.openLink(web.absoluteString, intent: .reveal, source: .detected)
        pane.openLink("/net/host/a.go", intent: .reveal, source: .detected)
        pane.openLink("file://otherhost/tmp/a.go", intent: .reveal, source: .detected)
        pane.openLink("//host/share/a.go", intent: .reveal, source: .detected)

        XCTAssertEqual(followed.overlaid.map(\.0), [web])
        XCTAssertTrue(followed.revealed.isEmpty)
        XCTAssertTrue(followed.opened.isEmpty)
    }

    private final class Forwarded {
        var clicks: [RemoteLinkClick] = []
        var surfaces: [GhosttySurfaceView?] = []
        var refusals: [(UUID, RemoteLinkRefusal)] = []
    }

    private func recordForwards(answer: RemoteLinkRefusal?) -> Forwarded {
        let forwarded = Forwarded()
        LinkOpener.shared.forward = { click, surface in
            forwarded.clicks.append(click)
            forwarded.surfaces.append(surface)
            return answer
        }
        LinkOpener.shared.refuse = { forwarded.refusals.append(($0, $1)) }
        return forwarded
    }

    func testARemotePaneForwardsAFilePathAndOpensNothingHere() {
        let session = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay75, overlayOpens: true)
        let forwarded = recordForwards(answer: nil)

        pane.openLink("/tmp/shot.png", intent: .normal, source: .detected)
        pane.openLink("src/main.py:42", intent: .normal, source: .detected)
        pane.openLink("file:///tmp/notes.md", intent: .browser, source: .detected)

        XCTAssertEqual(forwarded.clicks, [
            RemoteLinkClick(raw: "/tmp/shot.png", session: session.id, pane: session.paneIdentity, mode: .overlay75),
            RemoteLinkClick(raw: "src/main.py:42", session: session.id, pane: session.paneIdentity, mode: .overlay75),
            RemoteLinkClick(raw: "file:///tmp/notes.md", session: session.id, pane: session.paneIdentity, mode: .browser),
        ])
        XCTAssertTrue(forwarded.refusals.isEmpty)
        XCTAssertTrue(followed.images.isEmpty && followed.markdowns.isEmpty && followed.texts.isEmpty)
        XCTAssertTrue(followed.revealed.isEmpty && followed.opened.isEmpty)
    }

    func testARemotePaneReportsARefusedForwardAndARevealChordOnce() {
        let session = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let forwarded = recordForwards(answer: .originTooOld)

        pane.openLink("/tmp/notes.md", intent: .normal, source: .detected)
        pane.openLink("/tmp/notes.md", intent: .reveal, source: .detected)
        pane.openLink("x-custom://run", intent: .normal, source: .detected)

        XCTAssertEqual(forwarded.clicks.map(\.raw), ["/tmp/notes.md"])
        XCTAssertEqual(forwarded.refusals.map(\.1), [.originTooOld, .revealIntent])
        XCTAssertEqual(forwarded.refusals.map(\.0), [session.id, session.id])
        XCTAssertTrue(followed.revealed.isEmpty && followed.opened.isEmpty && followed.markdowns.isEmpty)
    }

    private final class Forwards {
        var asked: [(ForwardedPage, UUID)] = []
        var pending: [@MainActor (URL?) -> Void] = []
    }

    private func recordLoopbacks() -> Forwards {
        let forwards = Forwards()
        LinkOpener.shared.loopback = { page, row, done in
            forwards.asked.append((page, row))
            forwards.pending.append(done)
        }
        return forwards
    }

    private func remoteStore() -> AppStore {
        AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-input-tests-\(UUID().uuidString)")))
    }

    func testAScratchRunningOnItsOriginForwardsItsClicksThereAndALocalOneStaysHere() throws {
        let store = remoteStore()
        let workspace = store.addWorkspace(name: "work")
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", remoteHost: "buildbox"))
        let scratch = bareSurface()
        scratch.watermarkSession = session
        session.scratchSurface = scratch
        XCTAssertEqual(scratch.linkClickOrigin, .scratch(session.id))
        XCTAssertNil(scratch.linkClickRemoteSession)
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1, catalogOwned: true),
                         forSession: session.id)
        let origin = UUID()
        session.scratchDaemon = Session.ScratchDaemon(identity: origin, shown: true)
        let forwarded = recordForwards(answer: nil)
        _ = recordLinks(mode: .overlay, overlayOpens: true)

        scratch.openLink("src/a.py:3", intent: .normal, source: .detected)

        XCTAssertEqual(scratch.linkClickOrigin, .remotePane(session.id))
        XCTAssertEqual(scratch.linkClickRemoteSession, session.id)
        XCTAssertEqual(forwarded.clicks, [RemoteLinkClick(raw: "src/a.py:3", session: session.id, pane: origin, mode: .overlay)])
    }

    func testALoopbackLinkInARemotePaneOpensItsLocalEndOnceTheForwardAnswers() throws {
        let session = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let forwarded = recordForwards(answer: nil)
        let forwards = recordLoopbacks()
        let local = try XCTUnwrap(URL(string: "http://localhost:51000/app?x=1#top"))

        pane.openLink("http://localhost:3000/app?x=1#top", intent: .normal, source: .detected)

        XCTAssertEqual(forwards.asked.map(\.0), [try XCTUnwrap(ForwardedPage("http://localhost:3000/app?x=1#top"))])
        XCTAssertEqual(forwards.asked.map(\.1), [session.id])
        XCTAssertTrue(followed.overlaid.isEmpty && followed.opened.isEmpty)
        forwards.pending[0](local)
        XCTAssertEqual(followed.overlaid.map(\.0), [local])
        XCTAssertEqual(followed.overlaid.map(\.1), [session.id])

        pane.openLink("http://127.0.0.1:3000/", intent: .browser, source: .detected)
        forwards.pending[1](local)
        XCTAssertEqual(followed.opened, [local])

        pane.openLink("http://localhost:3000/", intent: .normal, source: .detected)
        forwards.pending[2](nil)
        XCTAssertEqual(forwarded.refusals.map(\.1), [.forwardFailed])
        XCTAssertEqual(followed.overlaid.count, 1)
        XCTAssertEqual(followed.opened, [local])
        XCTAssertTrue(forwarded.clicks.isEmpty)
    }

    func testALoopbackLinkInALocalPaneOrAnotherHostsAddressOpensAsTyped() throws {
        let localPane = bareSurface()
        localPane.session = Session(initialCwd: NSTemporaryDirectory())
        let remote = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        let remotePane = bareSurface()
        remotePane.session = remote
        let followed = recordLinks(mode: .browser, overlayOpens: false)
        let forwards = recordLoopbacks()

        localPane.openLink("http://localhost:3000/", intent: .normal, source: .detected)
        remotePane.openLink("https://example.com/", intent: .normal, source: .detected)

        XCTAssertTrue(forwards.asked.isEmpty)
        XCTAssertEqual(followed.opened.map(\.absoluteString), ["http://localhost:3000/", "https://example.com/"])
    }

    func testAnOverlayRunningAnOriginJobForwardsItsLoopbackLinkAndALocalOverlayDoesNot() throws {
        let store = remoteStore()
        let workspace = store.addWorkspace(name: "work")
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1), forSession: session.id)
        XCTAssertTrue(store.openOverlay(session.id, command: "less log"))
        let overlay = bareSurface()
        overlay.focusSession = session
        session.overlaySurface = overlay
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let forwards = recordLoopbacks()

        overlay.openLink("http://localhost:3000/", intent: .normal, source: .detected)

        XCTAssertTrue(forwards.asked.isEmpty)
        XCTAssertEqual(followed.opened.map(\.absoluteString), ["http://localhost:3000/"])
        XCTAssertTrue(store.closeOverlay(session.id))
        let job = PresentationOverlay(job: "j1", pane: nil, sizePercent: nil, backgroundColor: nil, follow: false, wait: false)
        XCTAssertTrue(store.presentReplicaOverlay(job, command: "ssh buildbox run-job j1", forSession: session.id) { _ in })
        session.overlaySurface = overlay

        overlay.openLink("http://localhost:3000/x", intent: .normal, source: .detected)

        XCTAssertEqual(overlay.linkClickOrigin, .programOverlay)
        XCTAssertEqual(forwards.asked.map(\.1), [session.id])
        forwards.pending[0](URL(string: "http://localhost:51000/x"))
        XCTAssertEqual(followed.opened.map(\.absoluteString), ["http://localhost:3000/", "http://localhost:51000/x"])
        XCTAssertTrue(followed.overlaid.isEmpty)
    }

    func testAClickNamesThePaneItsSurfaceShows() {
        let session = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        session.splitPaneIdentity = UUID()
        let primary = bareSurface()
        primary.session = session
        let split = bareSurface()
        split.session = session
        split.isSplitPane = true
        let forwarded = recordForwards(answer: nil)
        _ = recordLinks(mode: .overlay, overlayOpens: true)

        primary.openLink("/tmp/a.md", intent: .normal, source: .detected)
        split.openLink("/tmp/b.md", intent: .normal, source: .detected)

        XCTAssertEqual(forwarded.clicks.map(\.pane), [session.paneIdentity, session.splitPaneIdentity])
        XCTAssertNil(bareSurface().linkClickPane)
    }

    func testAPaneLinkGoesToTheOverlayInOverlayModeAndToTheBrowserWhenItCannotOpen() throws {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let url = try XCTUnwrap(URL(string: "https://example.com/pr/1"))

        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        pane.openLink(url.absoluteString, intent: .normal, source: .detected)
        XCTAssertEqual(shown.overlaid.map(\.0), [url])
        XCTAssertEqual(shown.overlaid.map(\.1), [session.id])
        XCTAssertEqual(shown.overlaid.map(\.2), [nil])
        XCTAssertTrue(shown.opened.isEmpty)

        let sized = recordLinks(mode: .overlay75, overlayOpens: true)
        pane.openLink(url.absoluteString, intent: .normal, source: .detected)
        XCTAssertEqual(sized.overlaid.map(\.2), [75])

        let refused = recordLinks(mode: .overlay, overlayOpens: false)
        pane.openLink(url.absoluteString, intent: .normal, source: .detected)
        XCTAssertEqual(refused.overlaid.count, 1)
        XCTAssertEqual(refused.opened, [url])
    }

    func testBrowserModeAHudAndNonWebLinksNeverReachTheOverlay() throws {
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let hud = bareSurface()
        hud.focusSession = session
        hud.hudBodyFile = "/tmp/agterm-test-hud-body-missing"
        defer { hud.hudBodyFile = nil }
        let web = try XCTUnwrap(URL(string: "https://example.com/"))
        let mail = try XCTUnwrap(URL(string: "mailto:a@example.com"))

        let browser = recordLinks(mode: .browser, overlayOpens: true)
        pane.openLink(web.absoluteString, intent: .normal, source: .detected)
        XCTAssertEqual(browser.opened, [web])

        let overlay = recordLinks(mode: .overlay, overlayOpens: true)
        hud.openLink(web.absoluteString, intent: .normal, source: .detected)
        pane.openLink(mail.absoluteString, intent: .normal, source: .detected)
        pane.openLink("file:///tmp/x.bin", intent: .normal, source: .detected)
        pane.openLink("x-custom://run", intent: .normal, source: .detected)
        XCTAssertEqual(overlay.opened, [web, mail])
        XCTAssertEqual(overlay.revealed, [URL(fileURLWithPath: "/tmp/x.bin", isDirectory: false)])
        XCTAssertTrue(browser.overlaid.isEmpty && overlay.overlaid.isEmpty)
    }

    func testCommandShiftClickOnADetectedURLOpensTheBrowserInOverlayMode() throws {
        let fixture = try LinkClickFixture(printing: "https://example.com/pr/1")
        defer { fixture.close() }
        let url = try XCTUnwrap(URL(string: "https://example.com/pr/1"))

        let plain = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: .command)
        fixture.click(flags: .command)
        fixture.wait { !plain.overlaid.isEmpty }
        XCTAssertEqual(plain.overlaid.map(\.0), [url], fixture.geometry)
        XCTAssertTrue(plain.opened.isEmpty)

        let chord = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: [.command, .shift])
        fixture.click(flags: [.command, .shift])
        fixture.wait { !chord.opened.isEmpty }
        XCTAssertEqual(chord.opened, [url], fixture.geometry)
        XCTAssertTrue(chord.overlaid.isEmpty)
    }

    // pins libghostty's click kinds: a GHOSTTY_REV that relabels a detected link or an OSC 8 one fails here.
    func testARealCommandClickOnADetectedPathRunsTheRuleAndAnOSC8LinkDoesNot() throws {
        let name = "agterm-opener-pin-\(UUID().uuidString.prefix(8)).md"
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        let absolute = URL(fileURLWithPath: "/tmp").appendingPathComponent(name)
        for file in [temp, absolute] { XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))) }
        defer { for file in [temp, absolute] { try? FileManager.default.removeItem(at: file) } }
        for text in [absolute.path, "file://\(absolute.path)", "example ./\(name)"] {
            let fixture = try LinkClickFixture(printing: text)
            defer { fixture.close() }
            let followed = recordLinks(mode: .overlay, overlayOpens: true)
            let runs = recordOpeners()
            LinkOpener.shared.exists = { FileManager.default.fileExists(atPath: $0) }
            fixture.move(flags: .command)
            fixture.click(flags: .command)
            fixture.wait { !runs.runs.isEmpty || !followed.markdowns.isEmpty }
            XCTAssertEqual(runs.runs.count, 1, "\(text): \(fixture.geometry)")
            XCTAssertTrue(followed.markdowns.isEmpty, text)
        }
        let fixture = try LinkClickFixture(printing: #"\033]8;;file://"# + absolute.path + #"\033\\example osc8 link\033]8;;\033\\"#)
        defer { fixture.close() }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners()
        fixture.move(flags: .command)
        fixture.click(flags: .command)
        fixture.wait { !followed.markdowns.isEmpty }
        XCTAssertEqual(followed.markdowns.map(\.0.path), [absolute.path], fixture.geometry)
        XCTAssertTrue(runs.runs.isEmpty)
    }

    func testCommandShiftClickOnAnOSC8LinkOpensItsTargetInTheBrowser() throws {
        let fixture = try LinkClickFixture(printing: #"\033]8;;https://example.com/osc\033\\open the pull request\033]8;;\033\\"#)
        defer { fixture.close() }
        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: [.command, .shift])
        fixture.click(flags: [.command, .shift])
        fixture.wait { !shown.opened.isEmpty }
        XCTAssertEqual(shown.opened, [try XCTUnwrap(URL(string: "https://example.com/osc"))], fixture.geometry)
        XCTAssertTrue(shown.overlaid.isEmpty)
    }

    func testShiftPressedUnderAStillPointerKeepsTheLinkHovered() throws {
        let fixture = try LinkClickFixture(printing: "https://example.com/pr/1")
        defer { fixture.close() }
        _ = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: .command)
        fixture.wait { fixture.surface.mouseShape == GHOSTTY_MOUSE_SHAPE_POINTER }
        fixture.flagsChanged(keyCode: 56, flags: [.shift, .command])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(fixture.surface.mouseShape, GHOSTTY_MOUSE_SHAPE_POINTER, fixture.geometry)
    }

    func testShiftPressedWithAButtonDownSkipsTheLinkHoverRefresh() throws {
        let fixture = try LinkClickFixture(printing: "https://example.com/pr/1")
        defer { fixture.close() }
        _ = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: .command)
        fixture.wait { fixture.surface.mouseShape == GHOSTTY_MOUSE_SHAPE_POINTER }
        fixture.surface.mouseButtonsDown = { true }
        fixture.flagsChanged(keyCode: 56, flags: [.shift, .command])
        fixture.wait { fixture.surface.mouseShape != GHOSTTY_MOUSE_SHAPE_POINTER }
        XCTAssertNotEqual(fixture.surface.mouseShape, GHOSTTY_MOUSE_SHAPE_POINTER, fixture.geometry)
    }

    func testCommandShiftClickOnAStillPointerWithoutAModifierChangeOpensTheBrowser() throws {
        let fixture = try LinkClickFixture(printing: "https://example.com/pr/1")
        defer { fixture.close() }
        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: [])
        fixture.click(flags: [.command, .shift])
        fixture.wait { !shown.opened.isEmpty }
        XCTAssertEqual(shown.opened, [try XCTUnwrap(URL(string: "https://example.com/pr/1"))], fixture.geometry)
    }

    func testCommandShiftClickUnderMouseCaptureFollowsTheOverlaySetting() throws {
        let fixture = try LinkClickFixture(printing: "https://example.com/pr/1", before: #"\033[?1000h"#)
        defer { fixture.close() }
        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.wait { fixture.surface.surface.map(ghostty_surface_mouse_captured) == true }
        fixture.move(flags: [.command, .shift])
        fixture.click(flags: [.command, .shift])
        fixture.wait { !shown.opened.isEmpty || !shown.overlaid.isEmpty }
        XCTAssertEqual(shown.overlaid.map(\.0), [try XCTUnwrap(URL(string: "https://example.com/pr/1"))], fixture.geometry)
        XCTAssertTrue(shown.opened.isEmpty)
    }

    func testCommandOptionClickOnAPrintedPathRevealsItWhereCommandClickShowsIt() throws {
        let fixture = try LinkClickFixture(printing: "/tmp/agterm-reveal-chord.go")
        defer { fixture.close() }
        let url = URL(fileURLWithPath: "/tmp/agterm-reveal-chord.go", isDirectory: false)

        let plain = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: .command)
        fixture.click(flags: .command)
        fixture.wait { !plain.texts.isEmpty }
        XCTAssertEqual(plain.texts.map(\.url), [url], fixture.geometry)

        let chord = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: [.command, .option])
        fixture.click(flags: [.command, .option])
        fixture.wait { !chord.revealed.isEmpty }
        XCTAssertEqual(chord.revealed, [url], fixture.geometry)
        XCTAssertTrue(chord.texts.isEmpty && chord.opened.isEmpty)
    }

    func testCommandOptionShiftClickUnderMouseCaptureRevealsThePath() throws {
        let fixture = try LinkClickFixture(printing: "/tmp/agterm-reveal-chord.go", before: #"\033[?1000h"#)
        defer { fixture.close() }
        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.wait { fixture.surface.surface.map(ghostty_surface_mouse_captured) == true }
        fixture.move(flags: [.command, .option, .shift])
        fixture.click(flags: [.command, .option, .shift])
        fixture.wait { !shown.revealed.isEmpty }
        XCTAssertEqual(shown.revealed, [URL(fileURLWithPath: "/tmp/agterm-reveal-chord.go", isDirectory: false)], fixture.geometry)
        let forwarded = fixture.forwardedMods(flags: [.command, .option, .shift]).rawValue
        XCTAssertNotEqual(forwarded & GHOSTTY_MODS_SHIFT.rawValue, 0, "shift stays, the bypass libghostty decides on")
        XCTAssertEqual(forwarded & (GHOSTTY_MODS_ALT.rawValue | GHOSTTY_MODS_ALT_RIGHT.rawValue), 0)
    }

    func testOptionClickAloneIsNotALinkClick() throws {
        let fixture = try LinkClickFixture(printing: "/tmp/agterm-reveal-chord.go")
        defer { fixture.close() }
        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.move(flags: .option)
        fixture.click(flags: .option)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertTrue(shown.revealed.isEmpty && shown.texts.isEmpty && shown.opened.isEmpty)
    }

    func testACommandOptionDragStartingOnOrCrossingALinkKeepsItsRectangleAndRevealsNothing() throws {
        let fixture = try LinkClickFixture(printing: #"/tmp/agterm-drag-target.go\nbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"#)
        defer { fixture.close() }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)

        fixture.drag(from: try fixture.cell(column: 1, rowsAboveCursor: 1), to: try fixture.cell(column: 5, rowsAboveCursor: 0),
                     flags: [.command, .option])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let fromLink = try XCTUnwrap(fixture.surface.readSelection(), fixture.geometry)
        XCTAssertTrue(fromLink.contains("\n"), "both rows are selected: \(fromLink)")
        XCTAssertFalse(fromLink.contains("agterm-drag-target"), "a rectangle stops at the drag's column: \(fromLink)")

        fixture.drag(from: try fixture.cell(column: 0, rowsAboveCursor: 0), to: try fixture.cell(column: 25, rowsAboveCursor: 1),
                     flags: [.command, .option])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        let acrossLink = try XCTUnwrap(fixture.surface.readSelection(), fixture.geometry)
        XCTAssertTrue(acrossLink.contains("agterm-drag-target"), "a rectangle keeps the upper row's columns: \(acrossLink)")
        XCTAssertFalse(acrossLink.contains("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"), "and the lower row's: \(acrossLink)")
        XCTAssertTrue(followed.revealed.isEmpty && followed.texts.isEmpty && followed.opened.isEmpty)
    }

    // regression: a drag ending within a few points of its press still crossed a row and lost its rectangle
    func testAShortCommandOptionDragAcrossARowStaysARectangle() throws {
        let fixture = try LinkClickFixture(printing: #"/tmp/agterm-drag-target.go\nbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"#)
        defer { fixture.close() }
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        // 0.3 cells right across the 60% column threshold and 1 point down across the row edge: under 3 points
        let start = try fixture.cell(column: 5, rowsAboveCursor: 1, across: 0.4, up: 0.5 / 17)
        let end = try fixture.cell(column: 5, rowsAboveCursor: 0, across: 0.7, up: 1 - 0.5 / 17)
        XCTAssertLessThan(hypot(end.x - start.x, end.y - start.y), 3)

        fixture.drag(from: start, to: end, flags: [.command, .option])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

        let selection = try XCTUnwrap(fixture.surface.readSelection(), fixture.geometry)
        XCTAssertTrue(selection.contains("\n"), "both rows are selected: \(selection)")
        XCTAssertFalse(selection.contains("agterm-drag-target"), "a one-column rectangle: \(selection)")
        XCTAssertTrue(followed.revealed.isEmpty && followed.texts.isEmpty)
    }

    func testAHudPanelForwardsTheRevealChordAsALinkClick() throws {
        let fixture = try LinkClickFixture(printing: "/tmp/agterm-reveal-chord.go")
        defer { fixture.close() }
        fixture.surface.hudBodyFile = "/tmp/agterm-test-hud-body-missing"
        defer { fixture.surface.hudBodyFile = nil }
        let shown = recordLinks(mode: .overlay, overlayOpens: true)
        fixture.passiveClick(flags: [.command, .option])
        fixture.wait { !shown.revealed.isEmpty }
        XCTAssertEqual(shown.revealed, [URL(fileURLWithPath: "/tmp/agterm-reveal-chord.go", isDirectory: false)], fixture.geometry)
    }

    func testCommandShiftClickInBrowserModeIsNotALinkClick() throws {
        let fixture = try LinkClickFixture(printing: "https://example.com/pr/1")
        defer { fixture.close() }
        let shown = recordLinks(mode: .browser, overlayOpens: true)
        fixture.move(flags: [.command, .shift])
        fixture.click(flags: [.command, .shift])
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        XCTAssertTrue(shown.opened.isEmpty && shown.overlaid.isEmpty)
    }

    func testAnsweringFocusedAskReturnsKeysToItsTerminal() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { terminal.teardown() }
        terminal.focusSession = fixture.session
        fixture.session.splitSurface = terminal
        fixture.session.splitFocused = true
        try fixture.open(pane: .right)
        fixture.mount()
        terminal.frame = CGRect(x: 300, y: 0, width: 300, height: 300)
        fixture.window.contentView?.addSubview(terminal, positioned: .below, relativeTo: nil)
        terminal.createSurface()
        let catcher = try XCTUnwrap(fixture.catcher)
        let askID = try XCTUnwrap(fixture.session.askPending?.id)
        fixture.window.makeFirstResponder(catcher)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: fixture.window.windowNumber, context: nil,
                                                 characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        catcher.keyDown(with: event)
        let deadline = Date(timeIntervalSinceNow: 1)
        while fixture.window.firstResponder !== terminal, Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertEqual(AskRegistry.shared.result(for: askID)?.result.result, .answered)
        XCTAssertTrue(fixture.window.firstResponder === terminal)
    }

    func testUncoveredProgramOverlayClickLeavesTheAskPaneAndKeepsTypingAvailable() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        try fixture.open(pane: .right)
        fixture.session.splitFocused = true
        fixture.mount()
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { terminal.teardown() }
        terminal.focusSession = fixture.session
        fixture.session.overlayActive = true
        fixture.session.overlaySurface = terminal
        terminal.frame = CGRect(x: 0, y: 0, width: 600, height: 300)
        fixture.window.contentView?.addSubview(terminal, positioned: .below, relativeTo: nil)
        terminal.createSurface()
        XCTAssertNotNil(terminal.surface)
        fixture.catcher?.grabFocus()
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 50, y: 100),
                                                   modifierFlags: [], timestamp: 0, windowNumber: fixture.window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        terminal.mouseDown(with: event)
        XCTAssertFalse(fixture.session.splitFocused)
        XCTAssertTrue(fixture.window.firstResponder === terminal)
        XCTAssertFalse(terminal.askBlocksFocus)
        XCTAssertNotNil(fixture.session.askPending)
    }

    func testMouseAndReparentFocusDoNotStealFromTheCoveredPaneAsk() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        try fixture.open(pane: .right)
        fixture.session.splitFocused = true
        fixture.mount()
        let catcher = try XCTUnwrap(fixture.catcher)
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { terminal.teardown() }
        terminal.focusSession = fixture.session
        fixture.session.splitSurface = terminal
        terminal.frame = CGRect(x: 300, y: 0, width: 300, height: 300)
        fixture.window.contentView?.addSubview(terminal, positioned: .below, relativeTo: nil)
        terminal.createSurface()
        XCTAssertNotNil(terminal.surface)
        fixture.window.makeFirstResponder(catcher)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 350, y: 100),
                                                   modifierFlags: [], timestamp: 0, windowNumber: fixture.window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        terminal.mouseDown(with: event)
        terminal.focusAfterReparent()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        XCTAssertTrue(fixture.window.firstResponder === catcher)
        XCTAssertTrue(terminal.askBlocksFocus)
        fixture.session.splitFocused = false
        XCTAssertFalse(terminal.askBlocksFocus)
    }

    private var surface: GhosttySurfaceView!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
            savedOpener = LinkOpener.shared
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            surface = nil
            LinkOpener.shared = savedOpener
        }
        try await super.tearDown()
    }

    func testSelectedRangeIsAnEmptyInsertionPointWithoutAComposition() {
        XCTAssertFalse(surface.hasMarkedText())
        XCTAssertEqual(surface.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testSelectedRangeIsTheImeSelectionWhileComposing() {
        surface._markedRange = NSRange(location: 0, length: 5)
        surface._selectedRange = NSRange(location: 5, length: 0)
        XCTAssertEqual(surface.selectedRange(), NSRange(location: 5, length: 0))
    }

    func testSelectedRangeDropsTheStaleImeSelectionOnceCompositionEnds() {
        surface._markedRange = NSRange(location: 0, length: 5)
        surface._selectedRange = NSRange(location: 5, length: 0)
        surface._markedRange = NSRange(location: NSNotFound, length: 0)
        XCTAssertEqual(surface.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testAConsumedHeldExitPrintsNothingAndAKeyStillClosesIt() {
        for modes in ["", "\\033[>1u", "\\033[>31u", "\\033[2h"] {
            let fixture = HeldExitFixture(leaving: modes)
            defer { fixture.close() }
            XCTAssertTrue(fixture.held, "modes \(modes)")
            XCTAssertTrue(fixture.screen.contains("remote screen"), "modes \(modes): \(fixture.screen)")
            XCTAssertFalse(fixture.screen.contains("Process exited"), "modes \(modes): \(fixture.screen)")

            fixture.key("a", keyCode: 0)
            fixture.wait { fixture.closed }

            XCTAssertTrue(fixture.closed, "modes \(modes)")
        }
    }

    func testPasteChordFollowsTheLayoutsChordRule() {
        struct Press {
            let name: String
            let keyCode: UInt16
            let produced: String
            let ascii: Bool
            let paste: Bool
        }
        let cases = [
            Press(name: "russian v position", keyCode: 9, produced: "м", ascii: false, paste: true),
            Press(name: "dvorak k at the v position", keyCode: 9, produced: "k", ascii: true, paste: false),
            Press(name: "dvorak v at the period position", keyCode: 47, produced: "v", ascii: true, paste: true),
            Press(name: "us v", keyCode: 9, produced: "v", ascii: true, paste: true),
            Press(name: "russian other key", keyCode: 8, produced: "с", ascii: false, paste: false),
        ]
        for press in cases {
            XCTAssertEqual(GhosttySurfaceView.isPasteChord(keyCode: press.keyCode, produced: press.produced,
                                                           layoutIsASCIICapable: press.ascii), press.paste, press.name)
        }
    }

    func testCommandVPastesThroughTheSeam() throws {
        final class Offers { var seen: [PasteOffer] = [] }
        let offers = Offers()
        let saved = PasteTransfer.shared
        defer { PasteTransfer.shared = saved }
        PasteTransfer.shared.text = { offer, _ in
            offers.seen.append(offer)
            return .failure(PasteFailure("recorded"))
        }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 1])
        let pasteboard = NSPasteboard.general
        let kept = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            item.types.forEach { type in item.data(forType: type).map { copy.setData($0, forType: type) } }
            return copy
        }
        defer {
            pasteboard.clearContents()
            if !kept.isEmpty { pasteboard.writeObjects(kept) }
        }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        terminal.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(terminal)
        terminal.createSurface()
        defer {
            terminal.teardown()
            window.close()
        }
        XCTAssertTrue(terminal.isRealized)
        func press(_ flags: NSEvent.ModifierFlags) throws {
            terminal.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)))
        }

        try press([.command, .shift])
        try press(.command)
        let deadline = Date(timeIntervalSinceNow: 5)
        while offers.seen.isEmpty, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }

        XCTAssertEqual(offers.seen, [PasteOffer(image: png)], "only ⌘V itself reaches the seam")
    }

    func testABareModifierLeavesAConsumedHeldExitOpen() {
        for modes in ["", "\\033[>31u"] {
            let fixture = HeldExitFixture(leaving: modes)
            defer { fixture.close() }

            fixture.modifier(keyCode: 56, flags: .shift)
            fixture.modifier(keyCode: 56, flags: [])
            fixture.wait(within: 0.5) { fixture.closed }

            XCTAssertFalse(fixture.closed, "modes \(modes)")
        }
    }
}

@MainActor
private final class HeldExitFixture {
    let surface: GhosttySurfaceView
    private let window: NSWindow
    private(set) var held = false
    private(set) var closed = false

    init(leaving modes: String) {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let script = "printf 'remote screen\(modes)'; sleep 0.4; printf '\(RemoteSession.paneModeReset)'; exit 3"
        surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                     command: CommandRestore.shellQuotedLine(["/usr/bin/env", "/bin/sh", "-c", script]),
                                     waitAfterCommand: true)
        surface.consumesHeldExit = true
        surface.onExitHeld = { [unowned self] in held = true }
        surface.onExit = { [unowned self] in closed = true }
        surface.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(surface)
        surface.createSurface()
        XCTAssertTrue(surface.isRealized)
        wait { self.held }
    }

    var screen: String { surface.readScreenText(all: false, lines: nil) ?? "" }

    func key(_ characters: String, keyCode: UInt16) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)
        surface.keyDown(with: event!)
    }

    func modifier(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "",
                                     charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)
        surface.flagsChanged(with: event!)
    }

    func wait(within seconds: TimeInterval = 5, _ done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    }

    func close() {
        surface.teardown()
        window.close()
    }
}

@MainActor
private final class LinkClickFixture {
    let surface: GhosttySurfaceView
    private let window: NSWindow
    private let session = Session(initialCwd: NSTemporaryDirectory())
    private var link = NSPoint.zero
    private let blank = NSPoint(x: 40, y: 20)

    init(printing text: String, before prefix: String = "") throws {
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "printf '\(prefix)\(text)'; cat")
        surface.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        surface.mouseButtonsDown = { false }
        window.contentView?.addSubview(surface)
        surface.createSurface()
        XCTAssertTrue(surface.isRealized)
        let printed = { self.surface.readScreenText(all: false, lines: nil).map { ["example", "pull request", "/tmp/"].contains(where: $0.contains) } == true }
        wait(printed)
        XCTAssertTrue(printed())
        let raw = try XCTUnwrap(surface.surface)
        let cell = try XCTUnwrap(surface.cellSize())
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        ghostty_surface_ime_point(raw, &x, &y, &w, &h)
        link = NSPoint(x: x - 6 * cell.width, y: surface.bounds.height - (y - cell.height / 2))
        XCTAssertTrue(surface.bounds.contains(link))
        surface.session = session
    }

    var geometry: String {
        "link=\(link) cell=\(String(describing: surface.cellSize())) shape=\(surface.mouseShape.rawValue) "
            + "screen=<<\(surface.readScreenText(all: false, lines: nil) ?? "nil")>>"
    }

    func close() {
        surface.teardown()
        window.close()
    }

    func move(flags: NSEvent.ModifierFlags) {
        for point in [blank, link] { surface.mouseMoved(with: mouseEvent(.mouseMoved, at: point, flags: flags)) }
    }

    func click(flags: NSEvent.ModifierFlags) {
        surface.mouseDown(with: mouseEvent(.leftMouseDown, at: link, flags: flags))
        surface.mouseUp(with: mouseEvent(.leftMouseUp, at: link, flags: flags))
    }

    /// cell is a window point inside a cell, `across` and `up` its fractions from the cell's left and bottom
    /// edges. The IME point is the cursor cell's horizontal midpoint at its bottom edge, as `readCursorColumn`
    /// solves it.
    func cell(column: Int, rowsAboveCursor rows: Int, across: Double = 0.5, up: Double = 0.5) throws -> NSPoint {
        let raw = try XCTUnwrap(surface.surface)
        let cell = try XCTUnwrap(surface.cellSize())
        let cursor = try XCTUnwrap(surface.readCursorColumn())
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        ghostty_surface_ime_point(raw, &x, &y, &w, &h)
        let column0 = x - (Double(cursor) + 0.5) * cell.width
        let rowBottom = y - Double(rows) * cell.height
        return NSPoint(x: column0 + (Double(column) + across) * cell.width, y: surface.bounds.height - rowBottom + up * cell.height)
    }

    func drag(from start: NSPoint, to end: NSPoint, flags: NSEvent.ModifierFlags) {
        surface.mouseMoved(with: mouseEvent(.mouseMoved, at: start, flags: flags))
        surface.mouseDown(with: mouseEvent(.leftMouseDown, at: start, flags: flags))
        // the release lands past the last drag event, as a real one can, so libghostty redraws from its mods
        for step in 1..<8 {
            let t = Double(step) / 8
            let point = NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            surface.mouseDragged(with: mouseEvent(.leftMouseDragged, at: point, flags: flags))
        }
        surface.mouseUp(with: mouseEvent(.leftMouseUp, at: end, flags: flags))
    }

    func forwardedMods(flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        surface.linkMods(mouseEvent(.leftMouseDown, at: link, flags: flags))
    }

    func passiveClick(flags: NSEvent.ModifierFlags) {
        let point = surface.convert(link, to: nil)
        surface.passivePointer(at: point, with: mouseEvent(.mouseMoved, at: link, flags: flags))
        surface.passiveClick(GHOSTTY_MOUSE_PRESS, with: mouseEvent(.leftMouseDown, at: link, flags: flags))
        surface.passiveClick(GHOSTTY_MOUSE_RELEASE, with: mouseEvent(.leftMouseUp, at: link, flags: flags))
    }

    func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        let event = NSEvent.keyEvent(with: .flagsChanged, location: link, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "",
                                     charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode)
        surface.flagsChanged(with: event!)
    }

    func wait(_ done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
}
