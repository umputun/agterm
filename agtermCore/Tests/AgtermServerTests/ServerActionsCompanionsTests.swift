import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsCompanionsTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession(split: Bool = false) throws -> Session {
        let session = try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: "/tmp", workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
        if split { _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on") }
        return session
    }

    private func presenter(for session: Session) async throws -> ServerStreamsTests.Viewer {
        var fds: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        harness.actions.streams.adoptPresentationStream(descriptor: fds[0], session: session.id)
        let viewer = ServerStreamsTests.Viewer(fd: fds[1])
        try viewer.send(.hello(PresentationHello(version: PresentationCodec.version, kinds: PresentationHub.supportedKinds,
                                                 mode: .presenter)))
        let snapshot = await offPool { viewer.first { if case .snapshot = $0 { true } else { false } } }
        #expect(snapshot != nil)
        try viewer.send(.presenterAcquire)
        let granted = await offPool { viewer.first { $0 == .presenterGranted || $0 == .presenterRefused } }
        #expect(granted == .presenterGranted)
        return viewer
    }

    @Test func aConvertWhoseParentCannotStartRegroupsAndEndsNothingItHeld() async throws {
        let session = try newSession()
        let companion = try harness.session(await harness.actions.createCompanion(session.id.uuidString, options: CompanionOptions(),
                                                                                  window: nil))
        let other = try newSession()
        harness.store.selectSession(other.id)
        let order = harness.store.workspaces.flatMap(\.sessions).map(\.id)
        harness.runner.failure = "zmx is gone"

        let reply = harness.actions.convertToCompanion(session.id.uuidString, window: nil)

        #expect(reply.error == "could not start the pane: zmx is gone")
        #expect(session.parentID == nil)
        #expect(companion.parentID == session.id)
        #expect(harness.store.workspaces.flatMap(\.sessions).map(\.id) == order)
        #expect(harness.store.selectedSessionID == other.id)
        let held = [session.paneIdentity, companion.paneIdentity].map(ZmxSupport.daemonName(for:))
        #expect(harness.runner.kills.allSatisfy { !held.contains($0) })
        #expect(session.daemonBackedPanes.contains(session.paneIdentity))
    }
}
