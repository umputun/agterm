import SwiftUI
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AppActionsRemoteCatalogTests: XCTestCase {
    private var directory: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var store: AppStore!
    private var mirror: RemoteCatalogMirror!
    private var remote: RemoteCatalogActions!
    private var recentClosedBefore = 0
    private let effects = Effects()
    private let runner = Recorder()
    private let workspaceID = UUID()
    private let emptyWorkspaceID = UUID()
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")

    private final class Effects: RemoteCatalogEffects {
        func attachCommand(host: String, pane: CatalogPane, claim _: Bool) -> String { "attach \(host) \(pane.daemon)" }
        func catalogRowAdded(_: Session) {}
        func catalogRowRemoved(_: UUID) {}
        func catalogRowEnded(_: UUID) {}
        func catalogPaneNeedsAttach(_: UUID, session _: UUID) {}
        func catalogBound(_: UUID) -> Bool { true }
        func catalogStateChanged(_: RemoteCatalogMirror.State) {}
    }

    @MainActor
    private final class Recorder {
        var lines: [String] = []
        var expectation: XCTestExpectation?
        var undoID: String?
        var losesReplies = false

        func run(_ argv: [String]) -> (Int32, String) {
            let line = (argv.last ?? "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
            lines.append(line)
            expectation?.fulfill()
            if losesReplies { return (255, "") }
            let opID = line.range(of: "--op-id ").map { String(line[$0.upperBound...].prefix(36)) } ?? ""
            var result = ControlResult()
            result.receipt = CatalogReceipt(opID: opID, epoch: "e1", outcome: .applied, rev: 1)
            if let undoID, line.contains("--undoable") {
                result.undoable = true
                result.undoID = undoID
            }
            let reply = (try? JSONEncoder().encode(ControlResponse(ok: true, result: result))) ?? Data()
            return (0, String(decoding: reply, as: UTF8.self))
        }
    }

    @MainActor
    private final class Asked {
        var calls: [(name: String, host: String, blocked: String?)] = []

        func answer(_ choice: AppActions.RemoteCloseChoice) -> AppActions.RemoteCloseChooser {
            { [self] name, host, blocked in
                calls.append((name, host, blocked))
                return choice
            }
        }
    }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-remote-close-\(UUID().uuidString)")
        library = WindowLibrary(directory: directory)
        let window = library.newRemoteWindow(host: "box")
        store = try XCTUnwrap(library.store(for: window.id))
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState())
        let runner = runner
        remote = RemoteCatalogActions(mirror: mirror, runner: { runner.run($0) })
        store.remoteActions = remote
        actions = AppActions(library: library)
        recentClosedBefore = library.recentClosedItems.count
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func catalogSession(_ id: UUID = UUID(), parent: UUID? = nil, ended: Bool = false, cwd: String = "/srv") -> CatalogSession {
        let pane = CatalogPane(identity: UUID(), daemon: "agterm-\(id.uuidString)", endpoint: Self.endpoint)
        return CatalogSession(fields: CatalogSessionFields(id: id, name: "s-\(id.uuidString.prefix(4))", parent: parent, cwd: cwd,
                                                           primary: pane.identity, axis: nil, shown: false,
                                                           lifecycle: ended ? .ended : .live),
                              panes: ended ? [] : [pane])
    }

    private func open(_ sessions: [CatalogSession], withEmptyWorkspace: Bool = false, spare: [CatalogSession] = [],
                      recent: [ControlRecentItem]? = nil) {
        var workspaces = [CatalogWorkspace(id: workspaceID, name: "main", sessions: sessions)]
        if withEmptyWorkspace || !spare.isEmpty { workspaces.append(CatalogWorkspace(id: emptyWorkspaceID, name: "spare", sessions: spare)) }
        _ = mirror.receive(.snapshot(CatalogSnapshot(epoch: "e1", rev: 0, catalogID: UUID(),
                                                     versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
                                                     workspaces: workspaces, recent: recent)))
    }

    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    private func close(_ ids: [UUID], answering choice: AppActions.RemoteCloseChoice) -> Asked {
        let asked = Asked()
        XCTAssertTrue(actions.closeRemote(ids, in: store, choose: asked.answer(choice)))
        return asked
    }

    private func closeWorkspace(_ id: UUID, answering choice: AppActions.RemoteCloseChoice) -> Asked {
        let asked = Asked()
        XCTAssertTrue(actions.closeRemoteWorkspace(id, in: store, choose: asked.answer(choice)))
        return asked
    }

    private func shownIDs() -> Set<UUID> { Set(store.workspaces.flatMap(\.sessions).map(\.id)) }

    private func hasWorkspace(_ id: UUID) -> Bool { store.workspaces.contains { $0.id == id } }

    private func assertClosedNothingLocally(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(store.pendingCloseSummary, file: file, line: line)
        XCTAssertEqual(library.recentClosedItems.count, recentClosedBefore, file: file, line: line)
    }

    func testDetachingASessionHidesItAndSendsNothing() {
        let entry = catalogSession()
        open([entry])

        let asked = close([entry.id], answering: .detach)
        settle()

        XCTAssertEqual(asked.calls.count, 1)
        XCTAssertEqual(asked.calls.first?.host, "box")
        XCTAssertNil(asked.calls.first?.blocked)
        XCTAssertFalse(shownIDs().contains(entry.id))
        XCTAssertEqual(mirror.detachedItems.map(\.id), [entry.id])
        XCTAssertTrue(runner.lines.isEmpty)
        assertClosedNothingLocally()
    }

    func testDetachingAWorkspaceHidesItAndSendsNothing() {
        let entry = catalogSession()
        open([entry], withEmptyWorkspace: true)

        let asked = closeWorkspace(workspaceID, answering: .detach)
        settle()

        XCTAssertEqual(asked.calls.count, 1)
        XCTAssertNil(asked.calls.first?.blocked)
        XCTAssertFalse(hasWorkspace(workspaceID))
        XCTAssertEqual(mirror.detachedItems.map(\.id), [workspaceID])
        XCTAssertTrue(runner.lines.isEmpty)
        assertClosedNothingLocally()
    }

    func testAnEndedParentWithALiveCompanionStillAsks() {
        let parent = catalogSession(ended: true)
        let companion = catalogSession(parent: parent.id)
        open([parent, companion])

        let asked = close([parent.id], answering: .cancel)
        settle()

        XCTAssertEqual(asked.calls.count, 1)
        XCTAssertTrue(runner.lines.isEmpty)
        assertClosedNothingLocally()
    }
}
