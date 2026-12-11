import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsReceiptsTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private var hub: CatalogHub { harness.actions.streams.catalogHub }

    private func args(_ base: ControlArgs = ControlArgs(), op: String, epoch: String? = nil) -> ControlArgs {
        var args = base
        args.opID = op
        args.epoch = epoch ?? hub.epoch
        return args
    }

    private func serve(_ cmd: Command, target: String? = nil, _ base: ControlArgs = ControlArgs(), op: String,
                       epoch: String? = nil) async -> ControlResponse {
        await harness.actions.serve(ControlRequest(cmd: cmd, target: target, args: args(base, op: op, epoch: epoch)))
    }

    private func plain(_ cmd: Command, target: String? = nil, _ args: ControlArgs? = nil) async -> ControlResponse {
        await harness.actions.serve(ControlRequest(cmd: cmd, target: target, args: args))
    }

    private var sessionCount: Int { harness.store.workspaces.flatMap(\.sessions).count }

    @Test func aRepeatedOperationNeverRunsTwice() async throws {
        let first = await serve(.sessionNew, op: "once")
        let count = sessionCount

        let second = await serve(.sessionNew, op: "once")

        #expect(sessionCount == count)
        #expect(second.result?.receipt == first.result?.receipt)
        #expect(second.ok)
    }

    @Test func aRefusalIsRecordedSoTheIdStaysRefused() async throws {
        _ = await serve(.sessionNew, op: "stale", epoch: "an-old-epoch")
        let count = sessionCount

        let retried = await serve(.sessionNew, op: "stale")

        #expect(sessionCount == count)
        #expect(retried.result?.receipt?.outcome == .refused)
    }

    @Test func aLookupFencesAnUnseenIdSoItsLateArrivalIsRefused() async {
        let lookup = await plain(.catalogOp, target: "late")
        let count = sessionCount

        let arrival = await serve(.sessionNew, op: "late")

        #expect(lookup.ok)
        #expect(lookup.result?.receipt == CatalogReceipt(opID: "late", epoch: hub.epoch, outcome: .fenced))
        #expect(sessionCount == count)
        #expect(!arrival.ok)
        #expect(arrival.result?.receipt?.outcome == .fenced)
    }

    private func lookup(_ opID: String, sent: CatalogPosition?) async -> ControlResponse {
        var args = ControlArgs()
        args.epoch = sent?.epoch
        args.rev = sent?.rev
        return await plain(.catalogOp, target: opID, args)
    }

    private func fillTable(droppingAt position: CatalogPosition) {
        var table = harness.store.catalogOperations ?? CatalogOperationTable()
        for index in 0...CatalogOperationTable.capacity {
            table.record(CatalogReceipt(opID: "filler\(index)", epoch: position.epoch, outcome: .noop), at: position)
        }
        harness.store.catalogOperations = table
    }

    @Test func aMissTheTablesDropCouldCoverIsUnknownAndStaysUnknown() async throws {
        let sent = CatalogPosition(epoch: hub.epoch, rev: hub.rev)
        fillTable(droppingAt: sent)
        let count = sessionCount

        let first = await lookup("lost", sent: sent)
        let again = await lookup("lost", sent: sent)
        let arrival = await serve(.sessionNew, op: "lost")
        let onDisk = try PersistenceStore(directory: URL(fileURLWithPath: harness.scratch.state)).loadChecked().catalogOperations

        #expect(first.ok)
        #expect(first.result?.receipt == CatalogReceipt(opID: "lost", epoch: hub.epoch, outcome: .unknown))
        #expect(again.result?.receipt?.outcome == .unknown)
        #expect(!arrival.ok)
        #expect(arrival.result?.receipt?.outcome == .unknown)
        #expect(sessionCount == count)
        #expect(onDisk?.receipt("lost")?.outcome == .unknown)
    }

    @Test func aPanePinnedCommandIsRefusedOnceThePanesChanged() async throws {
        let session = try harness.session(await plain(.sessionNew))
        _ = await plain(.sessionSplit, target: session.id.uuidString, ControlArgs(mode: "on"))
        let seen = try #require(harness.store.session(withID: session.id)?.splitPaneIdentity)
        _ = await plain(.sessionSplitClose, target: session.id.uuidString)
        _ = await plain(.sessionSplit, target: session.id.uuidString, ControlArgs(mode: "on"))
        let replacement = try #require(harness.store.session(withID: session.id)?.splitPaneIdentity)
        var args = ControlArgs()
        args.panes = [session.paneIdentity.uuidString, seen.uuidString]

        let reply = await serve(.sessionSplitClose, target: session.id.uuidString, args, op: "close-split")

        #expect(!reply.ok)
        #expect(reply.result?.receipt?.outcome == .refused)
        #expect(reply.error == "the session's panes changed; take the catalog again")
        #expect(harness.store.session(withID: session.id)?.splitPaneIdentity == replacement)
    }

    @Test func aReceiptThatCannotBeSavedIsNotHandedOut() async throws {
        let saved = harness.scratch.state + "/workspaces.json"
        try? FileManager.default.removeItem(atPath: saved)
        try FileManager.default.createDirectory(atPath: saved + "/blocker", withIntermediateDirectories: true)

        let unsaved = "the receipt for operation unsaved could not be saved; ask catalog.op for it"

        let reply = await serve(.workspaceNew, ControlArgs(name: "dev"), op: "unsaved")
        let fence = await plain(.catalogOp, target: "unseen")
        let lookupWhileBlocked = await plain(.catalogOp, target: "unsaved")
        let repeatWhileBlocked = await serve(.workspaceNew, ControlArgs(name: "dev"), op: "unsaved")
        let fenceAgainWhileBlocked = await plain(.catalogOp, target: "unseen")
        let lateArrival = await serve(.workspaceNew, ControlArgs(name: "late"), op: "unseen")

        #expect(reply == ControlResponse(ok: false, error: unsaved))
        #expect(fence == ControlResponse(ok: false, error: "could not save the fence for operation unseen"))
        #expect(lookupWhileBlocked == ControlResponse(ok: false, error: unsaved))
        #expect(repeatWhileBlocked == ControlResponse(ok: false, error: unsaved))
        #expect(fenceAgainWhileBlocked.ok == false)
        #expect(lateArrival.ok == false)
        #expect(harness.store.workspaces.filter { $0.name == "dev" }.count == 1)
        #expect(!harness.store.workspaces.contains { $0.name == "late" })

        try FileManager.default.removeItem(atPath: saved)
        let lookup = await plain(.catalogOp, target: "unsaved")
        let fenceLookup = await plain(.catalogOp, target: "unseen")
        let onDisk = try PersistenceStore(directory: URL(fileURLWithPath: harness.scratch.state)).loadChecked().catalogOperations

        #expect(lookup.ok)
        #expect(lookup.result?.receipt?.outcome == .applied)
        #expect(fenceLookup.result?.receipt?.outcome == .fenced)
        #expect(onDisk?.receipt("unsaved")?.outcome == .applied)
        #expect(onDisk?.receipt("unseen")?.outcome == .fenced)
    }
}
