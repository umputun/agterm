import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsRecentTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness(history: true) }

    private func newSession(cwd: String? = nil) throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: cwd, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private var entries: [ControlRecentItem] { harness.actions.listRecentClosed().result?.recent ?? [] }

    private func daemon(_ identity: UUID) -> String { ZmxSupport.daemonName(for: identity) }

    private var state: String { harness.scratch.state }

    private func journal(failing: Bool = false) throws {
        try FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
        if failing {
            let path = state + "/" + PendingCloseJournal.fileName
            try? FileManager.default.removeItem(atPath: path)
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        harness.actions.pendingCloses = PendingCloseJournal(directory: URL(fileURLWithPath: state))
    }

    private func journaled() throws -> [UUID] {
        try PendingCloseJournal(directory: URL(fileURLWithPath: state)).load().map(\.session)
    }

    private func failCatalogSaves() throws {
        let catalog = state + "/workspaces.json"
        try? FileManager.default.removeItem(atPath: catalog)
        try FileManager.default.createDirectory(atPath: catalog, withIntermediateDirectories: true)
    }

    @Test func anUndoInsideTheGraceBringsTheSessionBackWithItsDaemon() throws {
        let session = try newSession()

        let close = harness.actions.closeSession(session.id.uuidString, window: nil, undoable: true)
        let undoID = try #require(close.result?.undoID)
        #expect(close.result?.undoable == true)
        #expect(close.result?.recentID != nil)
        #expect(harness.store.session(withID: session.id) == nil)
        #expect(entries.map(\.sessionIDs) == [[session.id.uuidString]])

        let undo = harness.actions.undoClose(undoID)

        #expect(undo == ControlResponse(ok: true, result: ControlResult(id: undoID)))
        #expect(harness.store.session(withID: session.id) === session)
        #expect(harness.runner.kills.isEmpty)
        #expect(entries.isEmpty)
    }

    @Test func aCloseTheJournalCannotRecordIsFinalAndLeavesOtherPendingClosesAlone() throws {
        try journal()
        let earlier = try newSession()
        let earlierUndo = try #require(harness.actions.closeSession(earlier.id.uuidString, window: nil, undoable: true).result?.undoID)
        let session = try newSession()
        try journal(failing: true)

        let close = harness.actions.closeSession(session.id.uuidString, window: nil, undoable: true)

        #expect(close.ok)
        #expect(close.result?.undoable == false)
        #expect(close.result?.undoID == nil)
        #expect(close.result?.recentID != nil)
        #expect(harness.runner.kills == [daemon(session.paneIdentity)])
        #expect(entries.map(\.sessionIDs).contains([session.id.uuidString]))
        #expect(harness.store.pendingCloseID(ofSession: earlier.id)?.uuidString == earlierUndo)
    }

    @Test func anUndoWhoseCatalogDoesNotSaveIsAnErrorAndKeepsTheJournalAndEntry() async throws {
        try journal()
        let session = try newSession()
        let close = await harness.actions.serve(ControlRequest(cmd: .sessionClose, target: session.id.uuidString,
                                                               args: ControlArgs(undoable: true)))
        let undoID = try #require(close.result?.undoID)
        #expect(try journaled() == [session.id])
        try failCatalogSaves()

        let undo = await harness.actions.serve(ControlRequest(cmd: .sessionUndo, target: undoID))

        #expect(!undo.ok)
        #expect(try journaled() == [session.id])
        #expect(entries.map(\.sessionIDs) == [[session.id.uuidString]])
    }

    @Test func aReopenAfterTheGraceStartsAFreshShellInTheSavedDirectory() throws {
        let session = try newSession(cwd: harness.scratch.root)
        let recentID = try #require(harness.actions.closeSession(session.id.uuidString, window: nil).result?.recentID)
        #expect(harness.runner.kills == [daemon(session.paneIdentity)])

        let reply = harness.actions.openRecentClosed(recentID, window: nil)

        let open = try #require(reply.result?.recentOpen)
        #expect(open.complete)
        #expect(open.window == harness.catalog.id.uuidString)
        let restored = try #require(harness.store.session(withID: session.id))
        #expect(restored.daemonBackedPanes == [restored.paneIdentity])
        let launch = try #require(harness.runner.launches.last)
        #expect(launch.name == daemon(restored.paneIdentity))
        #expect(launch.argv.isEmpty)
        #expect(launch.directory == harness.scratch.root)
        #expect(entries.isEmpty)
    }

    @Test func aPaneThatCannotStartKeepsTheEntryAndLeavesNoRow() throws {
        let session = try newSession()
        let recentID = try #require(harness.actions.closeSession(session.id.uuidString, window: nil).result?.recentID)
        harness.runner.failure = "no zmx"

        let reply = harness.actions.openRecentClosed(recentID, window: nil)

        #expect(!reply.ok)
        #expect(reply.error?.contains("no zmx") == true)
        #expect(harness.store.session(withID: session.id) == nil)
        #expect(entries.map(\.id) == [recentID])
    }
}
