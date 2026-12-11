import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsZmxTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func running(_ identity: UUID, pid: Int32, clients: Int = 1) {
        harness.runner.records = (harness.runner.records ?? [])
            + [ZmxSessionRecord(name: ZmxSupport.daemonName(for: identity), clients: clients, leaderPID: pid)]
        harness.processes.shell(pid, job: pid + 1000)
    }

    @Test func leaderReadsAnswerFromTheScanWhileTheListingFails() throws {
        let killed = try newSession(), closed = try newSession()
        running(killed.paneIdentity, pid: 100)
        running(closed.paneIdentity, pid: 200)
        harness.runner.listFails = true
        harness.actions.foregroundArgv = { $0 == 100 ? ["htop"] : nil }

        let node = try #require(harness.actions.controlTree(window: nil).result?.tree?.workspaces.flatMap(\.sessions)
            .first { $0.id == killed.id.uuidString })
        #expect(node.foreground == ["htop"])
        #expect(harness.actions.killZmxDaemon(target: killed.id.uuidString, window: nil, pane: .left).ok)
        #expect(harness.actions.closeSession(closed.id.uuidString, window: nil).ok)

        #expect(harness.processes.signals.map(\.signal) == [SIGHUP, SIGHUP])
        #expect(harness.processes.signals.map(\.pids) == [[1100], [1200]])
    }

    @Test(arguments: [ZmxKillOutcome.staleSocket, .failed("SessionUnresponsive")])
    func aKillZmxDidNotConfirmLeavesThePane(outcome: ZmxKillOutcome) throws {
        let session = try newSession()
        running(session.paneIdentity, pid: 100)
        harness.runner.killOutcome = outcome

        let reply = harness.actions.killZmxDaemon(target: session.id.uuidString, window: nil, pane: .left)

        #expect(!reply.ok)
        #expect(harness.processes.signals.isEmpty)
        #expect(harness.store.session(withID: session.id) === session)
        #expect(session.daemonBackedPanes.contains(session.paneIdentity))
    }

    @Test func aPinnedKillOfAStalePaneRefusesBeforeAnyKill() throws {
        let session = try newSession()
        running(session.paneIdentity, pid: 100)
        let stale = UUID().uuidString

        let reply = harness.actions.killZmxPane(target: session.id.uuidString, window: nil, pane: .left, paneID: stale)

        #expect(reply == ControlResponse(ok: false, error: "pane \(stale) is no longer the left pane; nothing was killed"))
        #expect(harness.runner.confirmedKills.isEmpty)
        #expect(harness.runner.kills.isEmpty)
        #expect(harness.processes.signals.isEmpty)
        #expect(harness.store.session(withID: session.id) === session)
    }

    @Test func pruneKillsOnlyDetachedUnclaimedDaemonsWithoutForce() throws {
        let session = try newSession()
        running(session.paneIdentity, pid: 100, clients: 0)
        let orphan = UUID(), attached = UUID()
        running(orphan, pid: 200, clients: 0)
        running(attached, pid: 300, clients: 1)
        let name = ZmxSupport.daemonName(for: orphan)

        let reply = harness.actions.pruneZmxDaemons()

        #expect(reply.result?.affected == 1)
        #expect(reply.result?.text == "killed \(name)")
        #expect(harness.runner.confirmedKills.map(\.name) == [name])
        #expect(harness.runner.confirmedKills.map(\.force) == [false])
        #expect(harness.processes.signals.first?.pids == [1200])
        #expect(harness.store.session(withID: session.id) === session)
    }

    @Test func pruneLeavesTheDaemonOfACloseStillInsideItsGrace() throws {
        let session = try newSession()
        running(session.paneIdentity, pid: 100, clients: 0)
        _ = harness.actions.closeSession(session.id.uuidString, window: nil, undoable: true)

        #expect(harness.actions.pruneZmxDaemons().result?.text == "no orphan daemons")
        #expect(harness.runner.confirmedKills.isEmpty)
    }
}
