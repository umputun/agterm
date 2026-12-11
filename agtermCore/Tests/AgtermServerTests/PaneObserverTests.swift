import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct PaneObserverTests {
    private let harness: ServerHarness
    private let observer: PaneObserver
    private let directories = DirectoryBox()

    init() throws {
        harness = try ServerHarness()
        let directories = directories
        observer = PaneObserver(store: harness.store, panes: harness.panes, cwd: { directories.value[$0] })
    }

    final class DirectoryBox: @unchecked Sendable {
        var value: [Int32: String] = [:]
    }

    private func session(split: Bool = false) throws -> Session {
        let reply = harness.actions.createSession(ControlSessionCreateOptions(window: nil, cwd: "/tmp", workspace: nil,
                                                                              workspaceName: nil, createWorkspace: nil,
                                                                              command: nil, wait: nil, name: nil, after: nil,
                                                                              before: nil, noSelect: false))
        let session = try harness.session(reply)
        if split { _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on") }
        return session
    }

    private func record(_ identity: UUID, pid: Int32 = 100) -> ZmxSessionRecord {
        ZmxSessionRecord(name: ZmxSupport.daemonName(for: identity), clients: 0, leaderPID: pid)
    }

    private func exited(_ identity: UUID) {
        FileManager.default.createFile(atPath: harness.panes.exitRecord(identity), contents: Data("exited\n".utf8))
    }

    private var later: Date { Date().addingTimeInterval(1) }

    @Test func aRestartWithTheLeftPaneGoneAdoptsAndPromotesTheLiveSplit() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)
        session.daemonBackedPanes.removeAll()

        observer.apply([record(split)], listedAt: later)

        #expect(harness.store.session(withID: session.id) != nil)
        #expect(session.paneIdentity == split)
        #expect(!session.hasSplit)
        #expect(session.daemonBackedPanes == [split])
        #expect(!session.ended)
    }

    @Test func aPaneZmxCouldNotProbeStaysWhileAnAbsentOneSettles() throws {
        let busy = try session(), lost = try session()
        let listing = "name=\(ZmxSupport.daemonName(for: busy.paneIdentity))\terr=Timeout\tstatus=unreachable\n"

        observer.apply(try ZmxListParser.parse(listing), listedAt: later)

        #expect(!busy.ended)
        #expect(busy.daemonBackedPanes == [busy.paneIdentity])
        #expect(lost.ended)
    }

    @Test func anExitedLastPaneClosesTheSessionAndUsesItsRecord() throws {
        let session = try session()
        exited(session.paneIdentity)

        observer.apply([], listedAt: later)

        #expect(harness.store.session(withID: session.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.panes.exitRecord(session.paneIdentity)))
    }

    @Test func aParentWithCompanionsRespawnsItsExitedShell() async throws {
        let parent = try session()
        let companion = try harness.session(await harness.actions.createCompanion(parent.id.uuidString,
                                                                                 options: CompanionOptions(), window: nil))
        exited(parent.paneIdentity)
        let launches = harness.runner.launches.count

        observer.apply([record(companion.paneIdentity)], listedAt: later)

        #expect(harness.store.session(withID: parent.id) != nil)
        #expect(harness.runner.launches.count == launches + 1)
        #expect(harness.runner.launches.last?.name == ZmxSupport.daemonName(for: parent.paneIdentity))
        #expect(parent.daemonBackedPanes == [parent.paneIdentity])
    }

    @Test func aPaneStartedAfterTheListingBeganIsLeftAlone() throws {
        let listedAt = Date()
        let session = try session()

        observer.apply([], listedAt: listedAt)

        #expect(!session.ended)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test func aFailedListingChangesNothing() async throws {
        let session = try session()
        harness.runner.records = nil

        await observer.tick()

        #expect(!session.ended)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test func aScratchNoSessionOwnsIsEndedAtAnyListing() throws {
        let session = try session()
        let leftover = ZmxSupport.scratchDaemonName(for: UUID())
        let listing = [record(session.paneIdentity), ZmxSessionRecord(name: leftover, clients: 0, leaderPID: 300)]
        harness.runner.killFails = true

        observer.apply(listing, listedAt: later)
        harness.runner.killFails = false
        observer.apply(listing, listedAt: later)

        #expect(harness.runner.kills == [leftover, leftover])
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test func aPaneBeingRestartedIsNotSettledByAListingWithoutIt() throws {
        let session = try session()
        harness.panes.holdRestart(session.paneIdentity)

        observer.apply([], listedAt: later)

        #expect(!session.ended)
        #expect(session.daemonBackedPanes.contains(session.paneIdentity))
    }
}
