import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

@MainActor
struct ServerActionsProgressTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func node(_ session: Session) -> ControlSessionNode? {
        harness.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
    }

    @Test func aDaemonBackedPaneTakesTheWriteAndReadsItBack() throws {
        let session = try newSession()
        session.daemonBackedPanes = [session.paneIdentity]
        let write = ControlProgressWrite(report: .update(PaneProgress(state: .set, percent: 42)))

        let response = harness.actions.setSessionProgress(session.id.uuidString, window: nil, write: write)

        #expect(response.ok)
        #expect(response.result?.pane == "left")
        #expect(node(session)?.progress == [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    @Test func aPaneWithoutADaemonIsRefused() throws {
        let session = try newSession()
        session.daemonBackedPanes = []
        let write = ControlProgressWrite(report: .update(PaneProgress(state: .set, percent: 42)))

        let response = harness.actions.setSessionProgress(session.id.uuidString, window: nil, write: write)

        #expect(response == ControlResponse(ok: false, error: "no running terminal in left"))
        #expect(node(session)?.progress == nil)
    }

    @Test func aWriteExpires() throws {
        let session = try newSession()
        session.daemonBackedPanes = [session.paneIdentity]
        let write = ControlProgressWrite(report: .update(PaneProgress(state: .error, percent: nil)))

        #expect(harness.actions.setSessionProgress(session.id.uuidString, window: nil, write: write).ok)
        harness.store.tickProgress(now: Date().addingTimeInterval(ProgressBook.lifetime + 1))

        #expect(node(session)?.progress == nil)
    }
}

extension ServerStreamsTests {
    private func serveProgress(_ session: Session, _ mode: String, _ percent: Int?, pane: String? = nil) async -> ControlResponse {
        var args = ControlArgs(mode: mode, pane: pane)
        args.percent = percent
        return await harness.actions.serve(ControlRequest(cmd: .sessionProgress, target: session.id.uuidString, args: args))
    }

    @Test func aProgressWriteReachesTheRowsViewersAndItsEvents() async throws {
        let session = try newSession()
        session.daemonBackedPanes = [session.paneIdentity]
        let viewer = try await connect(session)
        defer { viewer.disconnect() }

        let anchor = try #require(harness.actions.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)).result?.events)

        let response = await serveProgress(session, "set", 42)

        #expect(response.result?.pane == "left", "\(response)")
        let frame = await offPool { viewer.first { if case .progress = $0 { true } else { false } } }
        #expect(frame == .progress(PresentationProgress(pane: session.paneIdentity, state: "set", percent: 42, remaining: ProgressBook.lifetime)))
        let events = harness.actions.readEvents(ControlEventReadOptions(cursor: ControlEventCursor(run: anchor.run, after: anchor.next),
                                                                        kinds: [.progress], limit: 100)).result?.events?.items
        #expect(events?.map(\.payload.transition) == ["started"])
        #expect(events?.first?.payload.percent == 42)
    }

    @Test func anOverlayJobsProgressWriteReachesItsPresenter() async throws {
        let session = try newSession()
        let viewer = try await presenter(for: session)
        defer { viewer.disconnect() }
        #expect(harness.actions.openSessionOverlay(session.id.uuidString, window: nil, options: ControlSessionOverlayOpenOptions(
            command: "make test", cwd: "/tmp", wait: false, sizePercent: nil, backgroundColor: nil)).ok)
        let request = await offPool { viewer.first { if case .overlayRequest = $0 { true } else { false } } }
        guard case .overlayRequest(let overlay)? = request else { Issue.record("no overlay request"); return }
        _ = harness.actions.streams.overlayJobs.claim(overlay.job, token: overlay.token) {}

        let response = await serveProgress(session, "set", 42, pane: "overlay")

        #expect(response.result?.pane == "overlay", "\(response)")
        let frame = await offPool { viewer.first { if case .jobProgress = $0 { true } else { false } } }
        #expect(frame == .jobProgress(PresentationJobProgress(job: overlay.job, state: "set", percent: 42, remaining: ProgressBook.lifetime)))
        #expect(harness.store.controlTree().workspaces.flatMap(\.sessions).allSatisfy { $0.progress == nil })
    }
}
