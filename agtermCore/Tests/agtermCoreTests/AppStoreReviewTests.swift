import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreReviewTests {
    private func source() -> ReviewSource {
        let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document)
        return ReviewSource(review: review, text: "one\n", content: .document("one\n", blocks: false))
    }

    private func splitStore() -> (AppStore, Session) {
        let store = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-tests-\(UUID().uuidString)")))
        let session = Session(initialCwd: "/tmp")
        session.hasSplit = true
        session.isSplit = true
        session.splitPaneIdentity = UUID()
        store.workspaces = [Workspace(name: "work", sessions: [session])]
        return (store, session)
    }

    @Test func hooksAndASwapLeaveTheSessionBlockedUntilTheReviewEnds() throws {
        let (store, session) = splitStore()
        let id = try store.openReview(source(), in: session.id, pane: .left).get()
        let opened = session.statusChangedAt
        store.setAgentIndicator(AgentIndicator(status: .idle, statusPane: .left), forSession: session.id)
        #expect(session.agentIndicator.status == .blocked)
        #expect(session.statusChangedAt == opened)
        store.setAgentIndicator(AgentIndicator(status: .active, statusPane: .right), forSession: session.id)
        #expect(session.agentIndicator == AgentIndicator(status: .blocked, blink: true, statusPane: .left))
        #expect(store.swapPanes(session.id, allowingUnrealized: true) == nil)
        #expect(session.agentIndicator == AgentIndicator(status: .blocked, blink: true, statusPane: .right))
        #expect(session.paneOverlay(.right)?.html?.source.reviewID == id)

        #expect(store.endReview(id, .submitted, by: .user) == nil)
        #expect(session.agentIndicator.status == .active)
        #expect(session.paneOverlay(.right) == nil)
    }

    @Test func anUndoneCloseBringsTheReviewBackAndAFinalOneCancelsIt() throws {
        let (store, session) = splitStore()
        store.workspaces[0].sessions.append(Session(initialCwd: "/tmp"))
        let id = try store.openReview(source(), in: session.id, pane: nil).get()
        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(ReviewRegistry.shared.entry(id) != nil)
        #expect(store.undoPendingClose())
        #expect(session.showsReview(id))
        #expect(session.agentIndicator.status == .blocked)

        #expect(store.softCloseSession(session.id, grace: 60))
        store.finalizeAllPendingCloses()
        #expect(ReviewRegistry.shared.answer(id)?.outcome == .cancelled)
    }

    @Test(arguments: [nil, OverlayPane.left]) func aReviewEndedInsideTheUndoTimeLeavesNoPageBehind(_ pane: OverlayPane?) throws {
        let (store, session) = splitStore()
        store.workspaces[0].sessions.append(Session(initialCwd: "/tmp"))
        let id = try store.openReview(source(), in: session.id, pane: pane).get()
        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(store.endReview(id, .cancelled, by: .control) == nil)
        #expect(store.undoPendingClose())
        #expect(!session.holdsReview(pane))
        #expect(session.agentIndicator.status == .idle)
    }

    @Test func aReviewReturnsWithItsReopenedWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = WindowLibrary(directory: directory)
        let window = library.newWindow(name: "second")
        let store = try #require(library.store(for: window.id))
        let session = try #require(store.workspaces.flatMap(\.sessions).first ?? store.activeSession)
        let id = try store.openReview(source(), in: session.id, pane: nil, sizePercent: 80).get()
        #expect(store.resizeOverlay(session.id, sizePercent: 40))
        store.save()
        store.keepReviews()
        session.teardownOverlaySlot()
        library.closeWindow(window.id)
        #expect(ReviewRegistry.shared.entry(id) != nil)

        let reopened = try #require(library.loadStore(for: window.id)?.session(withID: session.id))
        #expect(reopened.showsReview(id))
        #expect(reopened.overlaySizePercent == 40)
        #expect(reopened.agentIndicator.status == .blocked)

        library.removeWindow(window.id)
        #expect(ReviewRegistry.shared.answer(id)?.outcome == .cancelled)
    }

    @Test func aPageCannotEndAReview() throws {
        let (store, session) = splitStore()
        let id = try store.openReview(source(), in: session.id, pane: .right).get()
        defer { _ = store.endReview(id, .cancelled, by: .control) }
        for command in [Command.sessionOverlayClose, .sessionOverlaySubmit] {
            func refusal(_ pane: String?) -> ControlResponse? {
                let request = ControlRequest(cmd: command, target: session.id.uuidString, args: ControlArgs(pane: pane))
                return HtmlBridge.reviewRefusal(request) { _, _, pane in session.holdsReview(pane) }
            }
            #expect(refusal("right")?.ok == false)
            #expect(refusal("split")?.ok == false)
            #expect(refusal(nil) == nil)
        }
        #expect(store.submitHtmlOverlay(session.id, pane: .right, value: "x") == .review)
        #expect(ReviewRegistry.shared.entry(id) != nil)
    }
}
