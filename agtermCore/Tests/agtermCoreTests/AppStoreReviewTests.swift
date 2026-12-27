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

    @Test func aLaunchKeepsReviewsOfAttachedAndRemoteRows() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = WindowLibrary(directory: directory)
        let local = library.newWindow(name: "second"), remote = library.newRemoteWindow(host: "box"), attached = UUID()
        let origin = AttachedOriginSnapshot(host: "box", sessionID: UUID().uuidString, sessionName: "s",
                                            endpoint: ControlZmxEndpoint(executable: "/zmx", socketDirectory: "/run"),
                                            presentationVersion: nil, headless: false, page: false, panes: [])
        let row = AttachedSessionSnapshot(index: 0, session: SessionSnapshot(id: attached, customName: nil, cwd: "/tmp"), origin: origin)
        try library.persistenceStore(for: local.id).save(Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "w", sessions: [], attached: [row])]))
        let isLost = library.lostReviews()
        #expect(!isLost(ReviewPlace(session: attached, pane: nil, window: local.id)))
        #expect(!isLost(ReviewPlace(session: UUID(), pane: nil, window: remote.id)))
        #expect(isLost(ReviewPlace(session: UUID(), pane: nil, window: local.id)))
        #expect(isLost(ReviewPlace(session: attached, pane: nil, window: UUID())))
    }

    @Test func aReviewWaitsForASlotAViewerHasAndTakesItOnceFree() async throws {
        let (store, session) = splitStore()
        session.remoteOverlays.reserve(RemoteOverlaySlot(job: "job", pane: .left, owner: 1, sizePercent: nil))
        #expect(throws: ReviewOpenError.self) { try store.openReview(source(), in: session.id, pane: .left).get() }

        session.remoteOverlays.remove(job: "job")
        let id = try store.openReview(source(), in: session.id, pane: .left).get()
        defer { _ = store.endReview(id, .cancelled, by: .control) }
        store.keepReviews()
        #expect(store.openPaneOverlay(session.id, pane: .left, command: "top") == nil)
        store.restoreReviews(of: session)
        #expect(!session.showsReview(id))
        store.closePaneOverlay(session.id, pane: .left)
        for _ in 0..<100 where !session.showsReview(id) { await Task.yield() }
        #expect(session.showsReview(id))
    }

    enum VisitEnd: CaseIterable { case later, moved, overlayClosed, targetClosed, slotTaken }

    @Test(arguments: VisitEnd.allCases) func aReviewShownOverAnotherSessionGoesHomeStillOpen(_ end: VisitEnd) async throws {
        let (store, session) = splitStore()
        let target = Session(initialCwd: "/tmp")
        store.workspaces[0].sessions.append(target)
        let id = try store.openReview(source(), in: session.id, pane: .left).get()
        defer { _ = store.endReview(id, .cancelled, by: .control) }
        _ = ReviewRegistry.shared.apply(.note(ReviewAnchor(), "mine"), to: id)
        #expect(await store.moveReview(id, to: target.id) == nil)
        #expect(target.showsReview(id) && session.paneOverlay(.left) == nil)
        #expect(session.agentIndicator.status == .blocked && target.agentIndicator.status == .idle)

        switch end {
        case .later: #expect(await store.putReviewAside(id) == nil)
        case .moved: #expect(await store.moveReview(id, to: session.id) == nil)
        case .overlayClosed: #expect(await store.closeVisit(over: target.id)?.ok == true)
        case .targetClosed: #expect(store.softCloseSession(target.id, grace: 60))
        case .slotTaken:
            // another program took the slot while the review's last screen was still sending
            store.takeLocalPage(try #require(target.htmlOverlay).id.uuidString, in: target)
            #expect(store.openOverlay(target.id, command: "top"))
            store.showWaitingReviews(of: target)
        }
        for _ in 0..<100 where !session.showsReview(id) { await Task.yield() }
        #expect(session.paneOverlay(.left)?.html?.source.reviewID == id && !target.holdsReview(nil))
        #expect(ReviewRegistry.shared.entry(id)?.draft.notes.map(\.text) == ["mine"])
        #expect((ReviewRegistry.shared.entry(id)?.later != nil) == (end == .later))
    }

    // `overlay close` took the review away from an editor whose text was over the limit, and the text was gone
    @Test func closingTheOverlayOverAnotherSessionLeavesTextThatCannotBeSavedOnScreen() async throws {
        final class Screen: ReviewScreen {
            let name = "test"
            func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) { done(.refused("too long")) }
            func resume() {}
        }
        let (store, session) = splitStore(), screen = Screen()
        let target = Session(initialCwd: "/tmp")
        store.workspaces[0].sessions.append(target)
        let id = try store.openReview(source(), in: session.id, pane: nil).get()
        defer { _ = store.endReview(id, .cancelled, by: .control) }
        #expect(await store.moveReview(id, to: target.id) == nil)
        ReviewRegistry.shared.setScreen(screen, of: id)
        #expect(await store.closeVisit(over: target.id)?.ok == false)
        #expect(target.showsReview(id))
    }

    @Test func aReviewLeavesTheOtherSessionWithItsOwnOne() async throws {
        let (store, session) = splitStore()
        let target = Session(initialCwd: "/tmp")
        store.workspaces[0].sessions.append(target)
        let id = try store.openReview(source(), in: session.id, pane: nil).get()
        defer { _ = store.endReview(id, .cancelled, by: .control) }
        #expect(await store.moveReview(id, to: target.id) == nil)
        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(await store.moveReview(id, to: target.id) != nil)
        #expect(!target.holdsReview(nil))
        #expect(store.undoPendingClose())
        for _ in 0..<100 where !session.showsReview(id) { await Task.yield() }
        #expect(session.showsReview(id))

        #expect(await store.moveReview(id, to: target.id) == nil)
        store.keepReviews()
        #expect(!target.holdsReview(nil))
        store.restoreReviews(of: session)
        #expect(session.showsReview(id))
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
