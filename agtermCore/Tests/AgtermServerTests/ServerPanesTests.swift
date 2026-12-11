import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerPanesTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    @Test func unownedScratchDaemonsAreEndedAndTheRestKept() throws {
        let session = try harness.session(harness.actions.createSession(
            ControlSessionCreateOptions(window: nil, cwd: "/tmp", workspace: nil, workspaceName: nil, createWorkspace: nil,
                                        command: nil, wait: nil, name: nil, after: nil, before: nil, noSelect: false)))
        _ = harness.actions.scratchSession(session.id.uuidString, window: nil, mode: "on", command: nil)
        let owned = ZmxSupport.scratchDaemonName(for: try #require(session.scratchDaemon?.identity))
        let pane = ZmxSessionRecord(name: ZmxSupport.daemonName(for: UUID()), clients: 0, leaderPID: 1)
        let leftover = ZmxSessionRecord(name: ZmxSupport.scratchDaemonName(for: UUID()), clients: 1, leaderPID: 2)
        let mine = ZmxSessionRecord(name: owned, clients: 0, leaderPID: 3)
        let foreign = ZmxSessionRecord(name: "work", clients: 0, leaderPID: 4)

        let kept = harness.panes.endUnownedScratches([pane, leftover, mine, foreign])

        #expect(kept.map(\.name) == [pane.name, mine.name, foreign.name])
        #expect(harness.runner.kills == [leftover.name])
    }

    @Test func closingASessionResumesItsStoppedJobOnceTheShellIsGone() async throws {
        let session = try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew)))
        harness.runner.records = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: session.paneIdentity), clients: 1, leaderPID: 100)]
        harness.processes.ends = []
        harness.processes.shell(100, job: 1100)
        let processes = harness.processes
        processes.onSignal = { signal in
            if signal == SIGHUP { processes.table = [ProcessRecord(pid: 1100, started: 2, group: 1100, stopped: true)] }
        }

        _ = harness.actions.closeSession(session.id.uuidString, window: nil)

        let deadline = ContinuousClock.now + .seconds(120)
        while processes.signals.count < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(processes.signals.map(\.signal) == [SIGHUP, SIGCONT])
        #expect(processes.signals.map(\.pids) == [[1100], [1100]])
    }

    @Test func aKillThatOnlyCleanedAStaleSocketHangsUpNothing() async throws {
        let session = try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew)))
        harness.runner.records = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: session.paneIdentity), clients: 1, leaderPID: 100)]
        harness.processes.shell(100, job: 1100)
        harness.runner.killCleansStaleSocket = true

        _ = harness.actions.closeSession(session.id.uuidString, window: nil)

        #expect(harness.runner.kills == [ZmxSupport.daemonName(for: session.paneIdentity)])
        #expect(harness.processes.signals.isEmpty)
    }
}
