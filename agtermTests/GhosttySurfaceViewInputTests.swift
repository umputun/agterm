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

    private final class OpenerRuns {
        var runs: [(FileOpener, LinkPolicy.LinkLocation, GhosttySurfaceView)] = []
    }

    private func recordOpeners(regular: Bool? = true) -> OpenerRuns {
        let runs = OpenerRuns()
        let (keymap, _) = parseKeymap(#"open *.md,*.png,*.go,*.html,*.xlsx mdview "$AGT_PATH""#)
        LinkOpener.shared.opener = { keymap.opener(forFile: $0) }
        if let regular { LinkOpener.shared.isRegularFile = { _ in regular } }
        LinkOpener.shared.runOpener = { runs.runs.append(($0, $1, $2)) }
        return runs
    }

    private func spin(until done: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: 5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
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

    func testARuleTakesAFileNoPageShowsFromAPaneButNoLinkToAnotherTypeAndNothingFromTheQuickTerminal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("opener-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = { (name: String) in directory.appendingPathComponent(name).path }
        for name in ["report.xlsx", "quick.xlsx", "run.command"] { try Data("x".utf8).write(to: URL(fileURLWithPath: path(name))) }
        try FileManager.default.createSymbolicLink(atPath: path("trap.xlsx"), withDestinationPath: "run.command")
        let session = Session(initialCwd: NSTemporaryDirectory())
        let pane = bareSurface()
        pane.session = session
        let quick = bareSurface()
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let runs = recordOpeners(regular: nil)

        quick.openLink(path("quick.xlsx"), intent: .normal, source: .detected)
        pane.openLink(path("trap.xlsx"), intent: .normal, source: .detected)
        pane.openLink(path("report.xlsx"), intent: .normal, source: .detected)
        spin { runs.runs.count + followed.revealed.count == 3 }

        XCTAssertEqual(runs.runs.map(\.1.path), [path("report.xlsx")])
        XCTAssertEqual(Set(followed.revealed.map(\.path)), [path("quick.xlsx"), path("trap.xlsx")])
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

    func testARevealClickInARemotePaneSavesTheFileWhateverPrintedItsPath() {
        let session = Session(initialCwd: NSTemporaryDirectory(), remoteHost: "buildbox")
        let pane = bareSurface()
        pane.session = session
        let followed = recordLinks(mode: .overlay, overlayOpens: true)
        let forwarded = recordForwards(answer: nil)
        var saved: [String] = []
        LinkOpener.shared.save = { click, surface in
            XCTAssertTrue(surface === pane)
            saved.append(click.raw)
        }

        pane.openLink("./report.xlsx", intent: .reveal, source: .detected)
        pane.openLink("file:///srv/report.xlsx", intent: .reveal, source: .osc8)

        XCTAssertEqual(saved, ["./report.xlsx", "file:///srv/report.xlsx"])
        XCTAssertTrue(forwarded.clicks.isEmpty && forwarded.refusals.isEmpty)
        XCTAssertTrue(followed.revealed.isEmpty && followed.opened.isEmpty)
    }

    // pins libghostty's click kinds: a GHOSTTY_REV that relabels a detected link or an OSC 8 one fails here.
    func testARealCommandClickOnADetectedPathRunsTheRuleAndAnOSC8LinkDoesNot() throws {
        let name = "agterm-opener-pin-\(UUID().uuidString.prefix(8)).md"
        let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(name)
        let absolute = URL(fileURLWithPath: "/tmp").appendingPathComponent(name)
        for file in [temp, absolute] { XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data("x".utf8))) }
        defer { for file in [temp, absolute] { try? FileManager.default.removeItem(at: file) } }
        for text in [absolute.path, "file://\(absolute.path)", "example ./\(name):12"] {
            let fixture = try LinkClickFixture(printing: text)
            defer { fixture.close() }
            let followed = recordLinks(mode: .overlay, overlayOpens: true)
            let runs = recordOpeners()
            LinkOpener.shared.exists = { FileManager.default.fileExists(atPath: $0) }
            fixture.move(flags: .command)
            fixture.click(flags: .command)
            fixture.wait { !runs.runs.isEmpty || !followed.markdowns.isEmpty }
            XCTAssertEqual(runs.runs.map(\.1.line), [text.hasSuffix(":12") ? 12 : nil], "\(text): \(fixture.geometry)")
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

    // a cover shown or a scratch hidden under an open palette moved the keys off its field
    func testSurfaceFocusLeavesAnOpenPaletteItsKeys() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        let palette = PaletteController()
        fixture.actions.palette = palette
        GhosttySurfaceView.actions = fixture.actions
        defer { GhosttySurfaceView.actions = nil }
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
        fixture.window.contentView?.addSubview(field)
        palette.open(.actions)
        fixture.window.makeFirstResponder(field)
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat", autoFocus: true)
        defer { terminal.teardown() }
        terminal.focusSession = fixture.session
        terminal.frame = CGRect(x: 300, y: 0, width: 300, height: 300)
        fixture.window.contentView?.addSubview(terminal)
        XCTAssertNotNil(terminal.surface)
        XCTAssertTrue(fixture.window.firstResponder is NSText)
        terminal.focusAfterReparent()
        XCTAssertTrue(fixture.window.firstResponder is NSText)
        palette.close()
        terminal.focusAfterReparent()
        XCTAssertTrue(fixture.window.firstResponder === terminal)
    }

    // a split exiting in a background session took the keys from the selected one
    func testPaneExitInAnUnselectedSessionLeavesTheKeys() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        GhosttySurfaceView.actions = fixture.actions
        defer { GhosttySurfaceView.actions = nil }
        let primary = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { primary.teardown() }
        primary.focusSession = fixture.session
        primary.frame = CGRect(x: 300, y: 0, width: 300, height: 300)
        fixture.window.contentView?.addSubview(primary)
        XCTAssertNotNil(primary.surface)
        let split = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        split.isSplitPane = true
        fixture.session.surface = primary
        fixture.session.splitSurface = split
        let workspaceID = try XCTUnwrap(fixture.store.workspaces.first?.id)
        let other = try XCTUnwrap(fixture.store.addSession(toWorkspace: workspaceID, cwd: NSTemporaryDirectory()))
        XCTAssertEqual(fixture.store.selectedSessionID, other.id)
        let selected = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { selected.teardown() }
        selected.focusSession = other
        other.surface = selected
        selected.frame = CGRect(x: 300, y: 0, width: 300, height: 300)
        fixture.window.contentView?.addSubview(selected)
        XCTAssertNotNil(selected.surface)
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
        fixture.window.contentView?.addSubview(field)
        fixture.window.makeFirstResponder(field)
        agtermApp.handlePaneExit(split, store: fixture.store, sessionID: fixture.session.id)
        XCTAssertNil(fixture.session.splitSurface)
        XCTAssertTrue(fixture.window.firstResponder is NSText)
        primary.focusAfterReparent()
        XCTAssertTrue(fixture.window.firstResponder is NSText)
    }

    // the selected session's pane exit took the keys from a zoomed terminal or a dashboard to a hidden shell
    func testPaneExitBehindAZoomOrADashboardLeavesTheKeysUntilItEnds() throws {
        try assertPaneExit(keepsKeys: true) { _, other, zoom, _ in zoom.set(.on, target: .session(other, .primary)) }
        try assertPaneExit(keepsKeys: false) { exiting, _, zoom, _ in zoom.set(.on, target: .session(exiting, .split)) }
        try assertPaneExit(keepsKeys: true) { _, other, _, dashboard in
            dashboard.open(members: [DashboardMember(session: other, surface: .primary)], fontMode: .untouched)
        }
        try assertPaneExit(keepsKeys: false) { exiting, _, _, dashboard in
            dashboard.open(members: [DashboardMember(session: exiting, surface: .split)], fontMode: .untouched)
        }
    }

    // a Find ending or a sidebar appearing under the dashboard gave the keys to a terminal outside the grid
    func testFindAndTheSidebarUnderADashboardLeaveTheKeys() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        let dashboard = DashboardController()
        DashboardControllerRegistry.shared.register(fixture.windowID, controller: dashboard)
        defer { DashboardControllerRegistry.shared.unregister(fixture.windowID) }
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { terminal.teardown() }
        terminal.focusSession = fixture.session
        terminal.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        fixture.session.surface = terminal
        let grid = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        fixture.window.contentView?.addSubview(terminal)
        fixture.window.contentView?.addSubview(grid)
        agtermApp.wireSearchCallbacks(terminal, store: fixture.store, sessionID: fixture.session.id, actions: fixture.actions)
        fixture.window.makeFirstResponder(grid)
        dashboard.open(members: [DashboardMember(session: UUID(), surface: .primary)], fontMode: .untouched)
        let outline = SidebarOutlineView()
        fixture.window.contentView?.addSubview(outline)
        let sidebar = WorkspaceSidebar.Coordinator(store: fixture.store, actions: fixture.actions)
        sidebar.outlineView = outline

        terminal.onSearchEnd?()
        XCTAssertTrue(fixture.window.firstResponder === grid)
        sidebar.focusActiveTerminal()
        XCTAssertTrue(fixture.window.firstResponder === grid)

        dashboard.close()
        terminal.onSearchEnd?()
        XCTAssertTrue(fixture.window.firstResponder === terminal)
        fixture.window.makeFirstResponder(grid)
        sidebar.focusActiveTerminal()
        XCTAssertTrue(fixture.window.firstResponder === terminal)
    }

    private func assertPaneExit(keepsKeys: Bool, line: UInt = #line,
                                show: (UUID, UUID, TerminalZoomController, DashboardController) -> Void) throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        GhosttySurfaceView.actions = fixture.actions
        defer { GhosttySurfaceView.actions = nil }
        let workspaceID = try XCTUnwrap(fixture.store.workspaces.first?.id)
        let other = try XCTUnwrap(fixture.store.addSession(toWorkspace: workspaceID, cwd: NSTemporaryDirectory()))
        fixture.store.selectSession(fixture.session.id)
        let (zoom, dashboard) = (TerminalZoomController(), DashboardController())
        TerminalZoomRegistry.shared.register(fixture.windowID, controller: zoom)
        DashboardControllerRegistry.shared.register(fixture.windowID, controller: dashboard)
        defer {
            TerminalZoomRegistry.shared.unregister(fixture.windowID)
            DashboardControllerRegistry.shared.unregister(fixture.windowID)
        }
        let primary = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer { primary.teardown() }
        primary.focusSession = fixture.session
        primary.frame = CGRect(x: 300, y: 0, width: 300, height: 300)
        fixture.window.contentView?.addSubview(primary)
        let split = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        split.isSplitPane = true
        (fixture.session.surface, fixture.session.splitSurface) = (primary, split)
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
        fixture.window.contentView?.addSubview(field)
        fixture.window.makeFirstResponder(field)
        show(fixture.session.id, other.id, zoom, dashboard)

        agtermApp.handlePaneExit(split, store: fixture.store, sessionID: fixture.session.id)

        XCTAssertNil(fixture.session.splitSurface, line: line)
        XCTAssertEqual(fixture.window.firstResponder is NSText, keepsKeys, line: line)
        XCTAssertEqual(fixture.window.firstResponder === primary, !keepsKeys, line: line)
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
