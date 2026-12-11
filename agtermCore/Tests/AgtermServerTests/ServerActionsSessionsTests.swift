import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsSessionsTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession(command: String? = nil, cwd: String? = nil) -> ControlResponse {
        harness.actions.createSession(ControlSessionCreateOptions(window: nil, cwd: cwd, workspace: nil, workspaceName: nil,
                                                                  createWorkspace: nil, command: command, wait: nil, name: nil,
                                                                  after: nil, before: nil, noSelect: false))
    }

    @Test func aNewSessionStartsItsPaneDaemonWithThePaneEnvironment() throws {
        let reply = newSession(cwd: harness.scratch.root)
        let session = try harness.session(reply)

        let launch = try #require(harness.runner.launches.first)
        #expect(launch.name == ZmxSupport.daemonName(for: session.paneIdentity))
        #expect(launch.argv.isEmpty)
        #expect(launch.directory == harness.scratch.root)
        #expect(launch.environment["AGTERM_SESSION_ID"] == session.id.uuidString)
        #expect(launch.environment["AGTERM_PANE"] == "left")
        #expect(launch.environment["AGTERM_PANE_ID"] == session.paneIdentity.uuidString)
        #expect(launch.environment["AGTERM_WINDOW_ID"] == harness.catalog.id.uuidString)
        #expect(launch.environment["AGTERM_STATE_DIR"] == harness.scratch.state)
        #expect(launch.environment["AGTERM_SOCKET"] == harness.scratch.state + "/agterm.sock")
        #expect(launch.environment["ZMX_DIR"]?.hasPrefix(harness.scratch.runtime + "/agterm-zmx-") == true)
        #expect(launch.environment["ZMX_EXIT_FILE"] == harness.panes.exitRecord(session.paneIdentity))
        #expect(launch.environment["TERM"] == "xterm-ghostty")
        #expect(launch.environment["SHELL"] == "/bin/zsh")
        #expect(session.daemonBackedPanes == [session.paneIdentity])
        #expect(harness.store.selectedSessionID != session.id)
    }

    @Test(arguments: [(true as Bool?, "htop" as String?, "30" as String?), (false, "htop", nil), (nil, "htop", nil), (true, nil, nil)])
    func aNewPaneHoldsItsProgramOnlyWhenTheRequestAttachesIt(pending: Bool?, command: String?, hold: String?) async throws {
        var args = ControlArgs()
        args.attachPending = pending
        args.command = command

        try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew, args: args)))

        #expect(harness.runner.launches.last?.environment["ZMX_HOLD_UNTIL_ATTACH"] == hold)
    }

    @Test func aStaleExitRecordIsRemovedBeforeThePaneStarts() throws {
        let identity = UUID()
        let session = harness.store.addSession(toWorkspace: harness.store.workspaces[0].id, cwd: "/tmp", select: false)!
        let record = harness.panes.exitRecord(identity)
        try FileManager.default.createDirectory(atPath: (record as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: record, contents: Data("exited\n".utf8))

        #expect(harness.panes.start(.init(identity: identity, session: session, workspace: nil, pane: .left, directory: "/tmp")) == nil)

        #expect(!FileManager.default.fileExists(atPath: record))
    }

    @Test func closingASessionEndsEveryDaemonOfItsGroup() async throws {
        let session = try harness.session(newSession())
        _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on")
        let companion = try harness.session(await harness.actions.createCompanion(session.id.uuidString,
                                                                                 options: CompanionOptions(), window: nil))
        let names = Set([session.paneIdentity, session.splitPaneIdentity!, companion.paneIdentity].map(ZmxSupport.daemonName(for:)))

        let reply = harness.actions.closeSession(session.id.uuidString, window: nil)

        #expect(reply.result?.closed.map(Set.init) == Set([session.id.uuidString, companion.id.uuidString]))
        #expect(Set(harness.runner.kills) == names)
    }

    @Test func typeTheDaemonDoesNotConfirmIsAnErrorAndIsNotRetried() async throws {
        let session = try harness.session(newSession())
        harness.runner.typeFails = true

        let reply = await harness.actions.typeSession(session.id.uuidString, window: nil,
                                                      options: ControlSessionTypeOptions(text: "ls\n", select: false, pane: nil, paneID: nil))

        #expect(reply == ControlResponse(ok: false, error: "could not confirm that the pane's zmx daemon queued the input; do not retry automatically"))
        #expect(harness.runner.typed.map(\.bytes) == [Array("ls".utf8)])
    }

    @Test func typeByPaneIDFindsTheSplit() async throws {
        let session = try harness.session(newSession())
        _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on")
        let split = try #require(session.splitPaneIdentity)

        let reply = await harness.actions.typeSession(session.id.uuidString, window: nil,
                                                      options: ControlSessionTypeOptions(text: "x", select: false, pane: nil,
                                                                                         paneID: split.uuidString))

        #expect(reply.result?.pane == "right")
        #expect(harness.runner.typed.first?.name == ZmxSupport.daemonName(for: split))
    }
}
