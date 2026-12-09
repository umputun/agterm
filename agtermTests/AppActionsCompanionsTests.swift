import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AppActionsCompanionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var huds: HudRecorder!
    private var duplicator: RefusingDuplicator!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-companion-actions-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        actions = AppActions(library: library)
        huds = HudRecorder()
        duplicator = RefusingDuplicator()
        actions.remoteAttacher = huds
        actions.companionDuplicator = duplicator
    }

    override func tearDown() async throws {
        actions = nil
        library = nil
        huds = nil
        duplicator = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    // a refusal went only to the notification banner, which a user with banners hidden never sees
    func testARefusedDuplicateShowsTheReasonInATimedHudOverTheSession() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let windowID = try XCTUnwrap(library.windowID(for: store))

        actions.duplicateAsCompanion(session.id, in: store)

        XCTAssertEqual(duplicator.requests, [session.id])
        XCTAssertEqual(huds.opened.count, 1)
        let opened = try XCTUnwrap(huds.opened.first)
        XCTAssertEqual(opened.session, session.id.uuidString)
        XCTAssertEqual(opened.window, windowID.uuidString)
        XCTAssertTrue(opened.spec.message.contains(RefusingDuplicator.reason), opened.spec.message)
        XCTAssertEqual(opened.spec.hideAfter, AppActions.remoteAttachErrorSeconds)
    }

    func testRenamingASessionThatIsNotRemoteHappensAtOnceWithoutTheAttacher() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)

        actions.renameSession(session.id, to: "api", in: store)

        XCTAssertEqual(session.customName, "api")
        XCTAssertTrue(huds.renames.isEmpty)
    }

    func testARenameRefusedAfterAnotherSessionIsSelectedOpensNoHudOverTheHiddenSession() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let other = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", select: false))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1), forSession: session.id)
        huds.renameRefusal = RenameError.notConnected
        huds.whileRenaming = { store.selectSession(other.id) }

        actions.renameSession(session.id, to: "api", in: store)
        let deadline = Date().addingTimeInterval(5)
        while huds.renames.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        await Task.yield()

        XCTAssertEqual(huds.renames.map(\.1), ["api"])
        XCTAssertEqual(store.selectedSessionID, other.id)
        XCTAssertTrue(huds.opened.isEmpty)
    }

    func testConvertToCompanionNestsTheSessionUnderAFreshParentAndKeepsItSelected() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)

        actions.convertToCompanion(session.id, in: store)

        let parent = try XCTUnwrap(store.parent(of: session))
        XCTAssertNil(parent.parentID)
        XCTAssertEqual(store.selectedSessionID, session.id)
        XCTAssertTrue(huds.opened.isEmpty)
    }

    func testARefusedConvertShowsTheReasonInATimedHudOverTheSession() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let companion = try store.addCompanion(to: session.id).get()

        actions.convertToCompanion(companion.id, in: store)

        let opened = try XCTUnwrap(huds.opened.first)
        XCTAssertEqual(opened.session, companion.id.uuidString)
        XCTAssertTrue(opened.spec.message.contains(ConvertRefusal.alreadyCompanion.message), opened.spec.message)
        XCTAssertEqual(companion.parentID, session.id)
    }

    func testMoveCompanionPutsItUnderAnotherSessionAtTheSlot() throws {
        let store = try XCTUnwrap(library.activeStore)
        let first = try XCTUnwrap(store.activeSession)
        let companion = try store.addCompanion(to: first.id).get()
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let other = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory(), select: false))
        let resident = try store.addCompanion(to: other.id, options: CompanionOptions(select: false)).get()

        actions.moveCompanion(companion.id, under: other.id, at: 0, in: store)

        XCTAssertEqual(companion.parentID, other.id)
        let group = store.workspaces.first { $0.id == owner }?.sessions.filter { $0.parentID == other.id }.map(\.id)
        XCTAssertEqual(group, [companion.id, resident.id])
        XCTAssertTrue(huds.opened.isEmpty)
    }

    func testARefusedMoveShowsTheReasonInATimedHudOverTheSession() throws {
        let store = try XCTUnwrap(library.activeStore)
        let first = try XCTUnwrap(store.activeSession)
        let companion = try store.addCompanion(to: first.id).get()
        let sibling = try store.addCompanion(to: first.id).get()

        actions.moveCompanion(companion.id, under: sibling.id, at: nil, in: store)

        let opened = try XCTUnwrap(huds.opened.first)
        XCTAssertEqual(opened.session, companion.id.uuidString)
        XCTAssertTrue(opened.spec.message.contains(CompanionMoveRefusal.parentIsCompanion.message), opened.spec.message)
        XCTAssertEqual(opened.spec.hideAfter, AppActions.remoteAttachErrorSeconds)
        XCTAssertEqual(companion.parentID, first.id)
    }

    func testConvertToCompanionNestsATopLevelPageUnderAFreshParent() throws {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let page = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", content: .page))
        XCTAssertNil(store.openHtmlOverlay(page.id, pane: nil, overlay: HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil)),
                                           sizePercent: nil))

        actions.convertToCompanion(page.id, in: store)

        let parent = try XCTUnwrap(store.parent(of: page))
        XCTAssertEqual(parent.content, .terminal)
        XCTAssertEqual(store.selectedSessionID, page.id)
        XCTAssertTrue(huds.opened.isEmpty)
    }

    func testARefusedConvertOfARemotePageRowShowsTheReasonInATimedHud() throws {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let remote = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", remoteHost: "far", content: .page))

        actions.convertToCompanion(remote.id, in: store)

        let opened = try XCTUnwrap(huds.opened.first)
        XCTAssertEqual(opened.session, remote.id.uuidString)
        XCTAssertTrue(opened.spec.message.contains(ConvertRefusal.remoteSession.message), opened.spec.message)
        XCTAssertNil(remote.parentID)
    }
}

private final class RefusingDuplicator: CompanionDuplicating {
    static let reason = "right pane: the foreground program cannot be copied; nothing was created"
    private(set) var requests: [UUID] = []

    func duplicateCompanion(of id: UUID, in _: AppStore, select _: Bool,
                            recordsHistory _: Bool) -> Result<Session, CompanionDuplicateFailure> {
        requests.append(id)
        return .failure(CompanionDuplicateFailure(message: Self.reason))
    }
}

final class HudRecorder: RemoteAttaching {
    struct Opened {
        let session: String?
        let window: String?
        let spec: HudSpec
    }

    private(set) var opened: [Opened] = []
    private(set) var renames: [(UUID, String)] = []
    var renameRefusal: String?
    var whileRenaming: (() -> Void)?

    func remoteTree(host _: String?) async -> ControlResponse { ControlResponse(ok: false, error: "not scripted") }
    func remoteOrigin(host _: String) async -> RemoteOrigin { .unanswered }

    func attachRemoteSession(host _: String, session _: String, window _: String?, recordsHistory _: Bool) async -> ControlResponse {
        ControlResponse(ok: false, error: "not scripted")
    }

    func attachRemoteGroup(host _: String, session _: String, window _: String?, recordsHistory _: Bool) async -> ControlResponse {
        ControlResponse(ok: false, error: "not scripted")
    }

    func createRemoteCompanion(_: RemoteCompanionRequest, of _: UUID, in _: AppStore, selection _: AttachSelection,
                               progress _: (String) -> Void) async -> ControlResponse {
        ControlResponse(ok: false, error: "not scripted")
    }

    func remoteSessionOrigin(host _: String) async -> RemoteSessionOrigin { .failed("not scripted") }

    func createRemoteSession(_: RemoteSessionCreate, origin _: RemoteSessionCreate.Origin, destination _: RemoteSessionDestination,
                             recordsHistory _: Bool, progress _: (String) -> Void) async -> ControlResponse {
        ControlResponse(ok: false, error: "not scripted")
    }

    func openHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        opened.append(Opened(session: target, window: window, spec: spec))
        return ControlResponse(ok: true)
    }

    func closeHud(_: String?, window _: String?) -> ControlResponse { ControlResponse(ok: true) }

    func hudGeneration(session _: String) -> Int? { opened.isEmpty ? nil : opened.count }
    func attachedRoute(_: ControlRequest) -> RemoteRoute? { nil }
    func runRemoteRoute(_: RemoteRoute, recordsHistory _: Bool) async -> ControlResponse { ControlResponse(ok: false) }
    func reopenAttached(_: UUID, window _: String?, recordsHistory _: Bool) async -> ControlResponse { ControlResponse(ok: false) }
    func undoOriginClose(_: AttachedUndo, window _: String, recordsHistory _: Bool) async -> ControlResponse {
        ControlResponse(ok: false)
    }

    func renameSession(_ id: UUID, to name: String, in _: AppStore) async -> String? {
        renames.append((id, name))
        whileRenaming?()
        return renameRefusal
    }
}
