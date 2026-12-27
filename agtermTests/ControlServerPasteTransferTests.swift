import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerPasteTransferTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!
    private var runner: StubInputRunner!
    private var saved: PasteTransfer!
    private var covered: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = URL(fileURLWithPath: "/private/tmp/agterm-paste-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        library = WindowLibrary(directory: stateDir)
        server = ControlServer(library: library, actions: AppActions(library: library),
                               settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                               identity: AppIdentity(version: "test", commit: "test"), zmxClient: nil,
                               socketPath: stateDir.appendingPathComponent("control.sock").path)
        runner = StubInputRunner()
        saved = PasteTransfer.shared
        PasteTransfer.shared.staging = PasteStaging(root: stateDir.appendingPathComponent("paste"))
        PasteTransfer.shared.runner = runner
        PasteTransfer.shared.text = { [unowned self] offer, surface in await server.pasteText(offer, for: surface) }
    }

    override func tearDown() async throws {
        PasteTransfer.shared = saved
        covered.forEach(ZmxLeadBook.shared.forget)
        server = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testFilesPastedIntoARemotePaneInsertTheOriginPathsInOfferOrder() async throws {
        let view = try pane(remoteHost: "studio")
        let first = try file("a.txt"), second = try file("b c.txt")
        let web = try XCTUnwrap(URL(string: "https://example.com/x"))
        runner.reply = RemoteCommandResult(status: 0, stdout: #"{"paths":["/o/p/0/a.txt","/o/p/1/b c.txt"]}"#, stderr: "")

        let reason = await view.paste(PasteOffer(urls: [first, web, second]), drop: true).reason

        XCTAssertNil(reason)
        let call = try XCTUnwrap(runner.calls.first)
        XCTAssertTrue(call.argv.contains("studio"))
        XCTAssertTrue(call.argv.last?.contains("exec agtermctl paste receive") == true)
        XCTAssertTrue(call.bundle.contains("b c.txt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: call.input.deletingLastPathComponent().path),
                       "the bundle's temporary folder goes once the copy answered")
        await waitFor("the origin paths reach the pane") {
            view.readScreenText(all: false, lines: nil)?.contains("/o/p/0/a.txt https://example.com/x /o/p/1/b\\ c.txt") == true
        }
    }

    func testGhosttysOwnPasteHandsARemoteProgramNoFilePaths() async throws {
        let view = try pane(remoteHost: "studio")
        let copied = try file("my report.txt")
        preserveGeneralPasteboard()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([copied as NSURL])

        XCTAssertTrue(view.performBindingAction("paste_from_clipboard"))
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("marker-after", forType: .string)
        XCTAssertTrue(view.performBindingAction("paste_from_clipboard"))

        await waitFor("the later text paste reaches the pane") {
            view.readScreenText(all: false, lines: nil)?.contains("marker-after") == true
        }
        XCTAssertFalse(view.readScreenText(all: false, lines: nil)?.contains(ShellEscape.path(copied.path)) == true)
        XCTAssertTrue(runner.calls.isEmpty)
    }

    func testAPaneAnotherMacLeadsCopiesNothingAndSaysWhy() async throws {
        let session = try remoteSession().session
        let view = realizedView(session: session, paneToken: session.paneIdentity)
        session.surface = view
        cover(session.paneIdentity)
        var refusals: [String] = []
        PasteTransfer.shared.refuse = { _, reason in refusals.append(reason) }
        preserveGeneralPasteboard()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([try file("a.txt") as NSURL])

        view.paste(nil)

        XCTAssertEqual(refusals, [PaneLead.coveredRefusal])
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertTrue(stagedFiles().isEmpty)
    }

    func testAPaneWithNoConnectionRefusesPastesAndTyping() async throws {
        let session = try remoteSession().session
        let store = try XCTUnwrap(library.activeStore)
        let pane = session.paneIdentity
        let view = realizedView(session: session, paneToken: pane)
        session.surface = view
        addTeardownBlock { @MainActor in
            RemoteReconnectBook.shared.cancel(pane: pane)
            RemoteEndBook.shared.clear(pane: pane)
        }
        let shown = await settledScreen(view)
        var refusals: [String] = []
        PasteTransfer.shared.refuse = { _, reason in refusals.append(reason) }
        preserveGeneralPasteboard()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([try file("a.txt") as NSURL])

        RemoteReconnectBook.shared.wait(pane: pane, session: session.id, host: "studio", cover: false, now: Date())
        view.paste(nil)
        let whileWaiting = await server.injectText("lost", into: session.id, store: store, select: false, pane: nil)
        RemoteReconnectBook.shared.cancel(pane: pane)
        RemoteEndBook.shared.settle(pane: pane, session: session.id, host: "studio", name: "c")
        view.paste(nil)
        let onceEnded = await server.injectText("lost", into: session.id, store: store, select: false, pane: nil)
        RemoteEndBook.shared.clear(pane: pane)
        session.ended = true
        view.paste(nil)
        let inAnEndedRow = await server.injectText("lost", into: session.id, store: store, select: false, pane: nil)

        XCTAssertFalse(whileWaiting.ok)
        XCTAssertFalse(onceEnded.ok)
        XCTAssertFalse(inAnEndedRow.ok)
        XCTAssertEqual(refusals.count, 3)
        XCTAssertTrue(runner.calls.isEmpty)
        XCTAssertEqual(view.readScreenText(all: false, lines: nil), shown)
    }

    func testAPaneCoveredDuringTheCopyInsertsNothing() async throws {
        let session = try remoteSession().session
        let view = realizedView(session: session, paneToken: session.paneIdentity)
        session.surface = view
        let shown = await settledScreen(view)
        runner.hold = true
        runner.reply = RemoteCommandResult(status: 0, stdout: #"{"paths":["/o/p/0/a.txt"]}"#, stderr: "")
        var refusals: [String] = []
        PasteTransfer.shared.refuse = { _, reason in refusals.append(reason) }

        guard case .copying(let copy) = view.paste(PasteOffer(urls: [try file("a.txt")]), drop: false) else {
            return XCTFail("the paste should be copying")
        }
        await waitFor("the copy reaches the runner") { runner.waiting }
        let longestCopy = 15 + Double(PasteBundle.Limits.standard.totalBytes) / 1_000_000
        XCTAssertGreaterThan(session.hudSpec?.effectiveHideAfter ?? 0, longestCopy)
        cover(session.paneIdentity)
        runner.release()

        let reason = await copy.value
        XCTAssertEqual(reason, PaneLead.coveredRefusal)
        XCTAssertEqual(refusals, [PaneLead.coveredRefusal])
        XCTAssertEqual(view.readScreenText(all: false, lines: nil), shown)
    }

    func testPastedTextIsFramedOnlyWhenTheProgramAskedAndCannotCloseTheFrame() async throws {
        for (bracketed, expected) in [(true, "\u{1b}[200~a [201~b\nc\u{1b}[201~"), (false, "a [201~b\rc")] {
            let store = try XCTUnwrap(library.activeStore)
            let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSTemporaryDirectory()))
            let capture = stateDir.appendingPathComponent("raw-\(bracketed)")
            let mode = bracketed ? #"\033[?2004h"# : ""
            let view = realizedView(session: session, command: #"/bin/sh -c 'printf "\#(mode)READY"; stty raw -echo; exec cat > \#(capture.path)'"#)
            session.surface = view
            await waitFor("the program set its mode and started reading") {
                view.readScreenText(all: false, lines: nil)?.contains("READY") == true && FileManager.default.fileExists(atPath: capture.path)
            }

            let response = await server.pasteSessionText(session.id.uuidString, window: nil, pane: nil, paneID: nil,
                                                         text: "a\u{1b}[201~b\nc")

            XCTAssertTrue(response.ok, "\(response)")
            await waitFor("bracketed \(bracketed): the pty got the encoded paste") {
                (try? String(contentsOf: capture, encoding: .utf8)) == expected
            }
        }
    }

    private func pane(remoteHost: String?) throws -> GhosttySurfaceView {
        let session: Session
        if let remoteHost {
            session = try remoteSession(host: remoteHost).session
        } else {
            let store = try XCTUnwrap(library.activeStore)
            session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSTemporaryDirectory()))
        }
        let view = realizedView(session: session)
        session.surface = view
        return view
    }

    private func remoteSession(host: String = "studio") throws -> (store: AppStore, session: Session) {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSTemporaryDirectory(),
                                                     remoteHost: host))
        return (store, session)
    }

    private func cover(_ pane: UUID) {
        covered.append(pane)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: pane)
        _ = ZmxLeadBook.shared.apply(ZmxLeadNotice(title: "zmx-role;n:follower:1")!, pane: pane)
    }

    private func realizedView(session: Session, paneToken: UUID? = nil, command: String = "/bin/cat") -> GhosttySurfaceView {
        let env = paneToken.map { ["AGTERM_PANE_ID": $0.uuidString] } ?? [:]
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), fontSize: 12, command: command, env: env)
        view.session = session
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1800, height: 320), styleMask: [],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        addTeardownBlock { window.orderOut(nil) }
        XCTAssertTrue(view.isRealized)
        return view
    }

    private func file(_ name: String) throws -> URL {
        let url = stateDir.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        return url
    }

    private func stagedFiles() -> [URL] {
        let root = stateDir.appendingPathComponent("paste")
        let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        return (walk?.allObjects as? [URL] ?? []).filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }

    /// cat printing the marker back proves login has exec'd it, so a banner login writes first is already on screen
    private func settledScreen(_ view: GhosttySurfaceView) async -> String? {
        view.insertPasted(text: "settled\n")
        await waitFor("cat prints the marker back") {
            (view.readScreenText(all: false, lines: nil)?.components(separatedBy: "settled").count ?? 0) > 2
        }
        return view.readScreenText(all: false, lines: nil)
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), what)
    }
}

private final class StubInputRunner: RemoteInputCommandRunner, @unchecked Sendable {
    struct Call {
        let argv: [String]
        let input: URL
        let bundle: String
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var held: CheckedContinuation<Void, Never>?
    private var holding = false
    private var answer = RemoteCommandResult(status: 0, stdout: "", stderr: "")

    var reply: RemoteCommandResult {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }
    var hold: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }
    var calls: [Call] { lock.withLock { recorded } }
    var waiting: Bool { lock.withLock { held != nil } }

    func run(_ argv: [String], deadline: TimeInterval, input: URL) async -> RemoteCommandResult {
        let bundle = String(decoding: (try? Data(contentsOf: input)) ?? Data(), as: UTF8.self)
        lock.withLock { recorded.append(Call(argv: argv, input: input, bundle: bundle)) }
        if hold { await withCheckedContinuation { continuation in lock.withLock { held = continuation } } }
        return reply
    }

    func release() {
        lock.withLock {
            held?.resume()
            held = nil
        }
    }
}
