import Foundation
import Testing
@testable import agtermCore

@MainActor
struct HtmlPageOutcomesTests {
    let store = makeStore()
    let session: Session
    let outcomes = HtmlPageOutcomes.shared

    init() throws {
        let workspace = store.addWorkspace(name: "work")
        session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
    }

    private func open(pane: OverlayPane? = nil) throws -> UUID {
        let overlay = HtmlOverlay(source: .file(path: "/tmp/a/pick.html", grantRoot: nil))
        #expect(store.openHtmlOverlay(session.id, pane: pane, overlay: overlay, sizePercent: nil) == nil)
        return overlay.id
    }

    private func state(_ id: UUID) -> ControlHtmlPageOutcomeState? { outcomes.outcome(for: id)?.outcome }

    @Test func eachTransitionHappensOnce() {
        let outcomes = HtmlPageOutcomes()
        let id = UUID()
        outcomes.register(id)
        #expect(outcomes.submit(id, value: "first"))
        #expect(!outcomes.submit(id, value: "second"))
        outcomes.dismiss(id)
        #expect(outcomes.outcome(for: id)?.outcome == .submitted)
        #expect(outcomes.outcome(for: id)?.value == "first")
        let unknown = UUID()
        #expect(!outcomes.submit(unknown, value: "x"))
        outcomes.dismiss(unknown)
        #expect(outcomes.outcome(for: unknown) == nil)
    }

    @Test func retentionEvictsOldFinishedOutcomesButNeverAPendingOne() {
        let outcomes = HtmlPageOutcomes()
        let waiting = UUID()
        outcomes.register(waiting)
        let finished = (0..<(HtmlPageOutcomes.retainedLimit + 1)).map { _ in UUID() }
        for id in finished {
            outcomes.register(id)
            outcomes.dismiss(id)
        }
        #expect(outcomes.outcome(for: finished[0]) == nil)
        #expect(outcomes.outcome(for: finished[1])?.outcome == .dismissed)
        #expect(outcomes.outcome(for: waiting)?.outcome == .pending)
    }

    @Test func anOutcomeOutlivesItsPageAndSession() throws {
        let id = try open()
        #expect(store.submitHtmlOverlay(session.id, pane: nil, value: "kept") == nil)
        store.closeSession(session.id)
        #expect(outcomes.outcome(for: id)?.value == "kept")
    }

    @Test func aSoftClosedPageStaysPendingThroughUndoAndIsDismissedWhenTheCloseIsFinal() throws {
        let workspace = try #require(store.workspaces.first)
        let other = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let id = try open()
        #expect(store.softCloseSessions([session.id, other.id], grace: 60))
        #expect(state(id) == .pending)
        #expect(store.undoPendingClose())
        #expect(state(id) == .pending)
        #expect(store.softCloseSessions([session.id, other.id], grace: 60))
        store.finalizeAllPendingCloses()
        #expect(state(id) == .dismissed)
    }
}
