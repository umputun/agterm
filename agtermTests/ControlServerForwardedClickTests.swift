import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerForwardedClickTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!

    private final class Presenter: PresentationSink {
        var generation = 0
        var bodies: [PresentationFrame.Body] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            if bodies.isEmpty { generation = frame.gen }
            bodies.append(frame.body)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var requests: [PresentationPage] { bodies.compactMap { if case .pageRequest(let page) = $0 { page } else { nil } } }
        var refusals: [RemoteLinkRefusal] {
            bodies.compactMap { if case .linkRefused(let refusal) = $0 { refusal.reason } else { nil } }
        }
        var answers: [PresentationLinkRefusal] {
            bodies.compactMap { if case .linkRefused(let refusal) = $0 { refusal } else { nil } }
        }
        var snapshots: [PresentationLinkSnapshot] {
            bodies.compactMap { if case .linkSnapshot(let snapshot) = $0 { snapshot } else { nil } }
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-forwarded-click-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        library = WindowLibrary(directory: stateDir)
        server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9", commit: "testsha"),
            socketPath: stateDir.appendingPathComponent("control.sock").path
        )
    }

    override func tearDown() async throws {
        server.stop()
        server = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    func testARelativePathOpensAtItsLineAgainstTheClickedPanesOwnDirectory() async throws {
        let (store, session) = try addSession()
        store.toggleSplit(session.id)
        let left = stateDir.appendingPathComponent("left/src", isDirectory: true)
        let right = stateDir.appendingPathComponent("right/src", isDirectory: true)
        for dir in [left, right] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("x = 1\n".utf8).write(to: dir.appendingPathComponent("x.py"))
        }
        session.currentCwd = left.deletingLastPathComponent().path
        session.splitCwd = right.deletingLastPathComponent().path
        let presenter = try present(session)

        click("src/x.py:42", in: session, pane: session.paneIdentity)
        try await waitUntil { presenter.requests.count == 1 }
        XCTAssertTrue(store.closeRemoteOverlay(session.id, pane: nil))
        click("./src/x.py", in: session, pane: try XCTUnwrap(session.splitPaneIdentity))
        try await waitUntil { presenter.requests.count == 2 }

        XCTAssertEqual(presenter.requests.map(\.source), [.text(path: left.appendingPathComponent("x.py").path, line: 42),
                                                         .text(path: right.appendingPathComponent("x.py").path, line: nil)])
        XCTAssertTrue(presenter.refusals.isEmpty)
    }

    func testALeadingViewersClickReturnsItsPageAndRefusalToThatViewer() async throws {
        let (_, session) = try addSession()
        let holder = try present(session)
        let leader = try viewer(session, leads: [session.paneIdentity])
        let id = try XCTUnwrap(viewerID)
        let file = try write("a.md", "# a\n")
        let send = { (raw: String) in
            self.server.presentationHub.receive(PresentationFrame(gen: leader.generation, rev: 1, body: .linkClick(
                PresentationLinkClick(raw: raw, pane: session.paneIdentity, mode: .overlay))), from: id)
        }

        send(stateDir.appendingPathComponent("gone.md").path)
        try await waitUntil { !leader.refusals.isEmpty }
        send(file)
        try await waitUntil { !leader.requests.isEmpty }

        XCTAssertEqual(leader.refusals, [.notFound])
        XCTAssertEqual(leader.requests.map(\.source), [.markdown(path: file)])
        XCTAssertTrue(holder.requests.isEmpty && holder.refusals.isEmpty)
    }

    private var subscriber: PresentationHub.SubscriberID?

    func testAClickASelectorTakesIsOfferedItsFileOnceInsteadOfAPage() async throws {
        let (_, session) = try addSession()
        let presenter = try present(session, snapshots: true)
        _ = try write("notes.md", "# notes\n")
        let id = UUID()

        clickForSnapshot("./notes.md", in: session, click: id, openers: ["*.md"])
        try await waitUntil { !presenter.snapshots.isEmpty }

        let snapshot = try XCTUnwrap(presenter.snapshots.first)
        XCTAssertEqual(snapshot.click, id)
        XCTAssertEqual(snapshot.name, "notes.md")
        XCTAssertEqual(snapshot.size, 8)
        XCTAssertTrue(presenter.requests.isEmpty)
        XCTAssertNil(session.htmlOverlay)
        XCTAssertTrue(server.claimPageServe(snapshot.token).ok)
        XCTAssertFalse(server.claimPageServe(snapshot.token).ok)

        _ = try write("report.xlsx", "sheet")
        clickForSnapshot("./report.xlsx", in: session, click: UUID(), openers: ["*.xlsx"])
        try await waitUntil { presenter.snapshots.count == 2 }
        XCTAssertEqual(presenter.snapshots.last?.name, "report.xlsx")
        XCTAssertTrue(presenter.refusals.isEmpty)
    }

    func testAClickToSaveIsOfferedItsFileAndNeverAPage() async throws {
        let (_, session) = try addSession()
        let presenter = try present(session, snapshots: true)
        let size = MarkdownPage.maxBytes + 1
        _ = try write("long.md", String(repeating: "a", count: size))
        XCTAssertEqual(truncate(try write("huge.zip", ""), 64 << 20 + 1), 0)
        try FileManager.default.createDirectory(at: stateDir.appendingPathComponent("folder"), withIntermediateDirectories: true)
        let huge = UUID()

        clickForSnapshot("./long.md", in: session, click: UUID(), save: true)
        try await waitUntil { !presenter.snapshots.isEmpty }
        clickForSnapshot("./huge.zip", in: session, click: huge, save: true)
        try await waitUntil { presenter.answers.count == 1 }
        clickForSnapshot("./folder", in: session, click: UUID(), save: true)
        try await waitUntil { presenter.answers.count == 2 }

        XCTAssertEqual(presenter.snapshots.map(\.name), ["long.md"])
        XCTAssertEqual(presenter.snapshots.map(\.size), [size])
        XCTAssertEqual(presenter.answers.first?.click, huge)
        XCTAssertEqual(presenter.refusals, [.tooLarge, .unreadable])
        XCTAssertTrue(presenter.requests.isEmpty)
    }

    private func clickForSnapshot(_ raw: String, in session: Session, click: UUID, openers: [String]? = nil, only: Bool? = nil,
                                  save: Bool? = nil) {
        session.currentCwd = stateDir.path
        let holder = server.presentationHub.presenter(of: session.id) ?? -1
        server.receiveForwardedClick(PresentationLinkClick(raw: raw, pane: session.paneIdentity, mode: .overlay, click: click,
                                                           openers: openers, snapshotOnly: only, save: save),
                                     forSession: session.id, from: holder)
    }

    private func present(_ session: Session, liveText: Bool = false, snapshots: Bool = false, pdf: Bool = true) throws -> Presenter {
        for pane in [session.paneIdentity] + [session.splitPaneIdentity].compactMap({ $0 }) { lead(.follower, pane: pane) }
        server.attachPresentationHub()
        let sink = Presenter()
        let kinds = PresentationHub.pageKinds + [PresentationHub.pageContentKind, PresentationHub.pageDocumentKind,
                                                 PresentationHub.linkClickKind, PresentationHub.pageLinksKind]
            + (liveText ? [PresentationHub.pageTextKind] : []) + (snapshots ? [PresentationHub.linkSnapshotKind] : [])
            + (pdf ? [PresentationHub.pagePdfKind] : [])
        let id = try server.presentationHub.subscribe(
            session: session.id, hello: PresentationHello(version: 1, kinds: kinds, mode: .presenter), sink: sink
        ) { PresentationSnapshot(status: nil, hud: nil) }
        server.presentationHub.receive(PresentationFrame(gen: sink.generation, rev: 0, body: .presenterAcquire), from: id)
        subscriber = id
        return sink
    }

    private func viewer(_ session: Session, leads: [UUID]) throws -> Presenter {
        let sink = Presenter()
        let kinds = PresentationHub.pageKinds + [PresentationHub.pageContentKind, PresentationHub.linkClickKind,
                                                 PresentationHub.pageLinksKind, PresentationHub.leadReportKind]
        let id = try server.presentationHub.subscribe(
            session: session.id, hello: PresentationHello(version: 1, kinds: kinds, mode: .presenter), sink: sink
        ) { PresentationSnapshot(status: nil, hud: nil) }
        server.presentationHub.receive(PresentationFrame(gen: sink.generation, rev: 0, body: .leadReport(
            PresentationLeadReport(leaders: leads))), from: id)
        viewerID = id
        return sink
    }

    private var viewerID: PresentationHub.SubscriberID?

    private func click(_ raw: String, in session: Session, pane: UUID, mode: LinkOpenMode = .overlay) {
        let holder = server.presentationHub.presenter(of: session.id) ?? -1
        server.receiveForwardedClick(PresentationLinkClick(raw: raw, pane: pane, mode: mode), forSession: session.id, from: holder)
    }

    private func lead(_ role: ZmxLeadRole, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: pane)
        }
    }

    private func write(_ name: String, _ text: String) throws -> String {
        let url = stateDir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url.path
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("condition not reached") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func addSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        return (store, try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: stateDir.path)))
    }
}
