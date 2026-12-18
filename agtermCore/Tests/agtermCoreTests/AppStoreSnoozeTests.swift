import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreSnoozeTests {
    @Test func aCompanionWhoseOwnSnoozeEndsFirstStaysHiddenWithItsParent() throws {
        let store = makeStore()
        let start = Date()
        store.snoozeNow = { start }
        let ws = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let companion = try store.addCompanion(to: parent.id).get()
        #expect(store.snooze([parent.id], until: start.addingTimeInterval(7200)))
        #expect(store.snooze([companion.id], until: start.addingTimeInterval(3600)))

        store.snoozeNow = { start.addingTimeInterval(5400) }
        store.sweepSnoozes()

        #expect(companion.snooze == nil)
        #expect(store.isSnoozeHidden(companion))
        #expect(!store.navigableSessions.contains { $0.id == companion.id })
    }

    @Test func snoozingTheLastFlaggedSelectedSessionMovesTheSelectionToAShownSession() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let other = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let flagged = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        store.setFlag(true, forSession: flagged.id)
        store.setSidebarMode(.flagged)

        #expect(store.snooze([flagged.id], until: Date().addingTimeInterval(3600)))

        #expect(store.selectedSessionID == other.id)
        store.snooze([other.id], until: Date().addingTimeInterval(3600))
        #expect(store.selectedSessionID == nil)
    }

    @Test func aFlaggedSnoozeEndingLeavesAStickyUnflaggedSelectionAlone() throws {
        let store = makeStore()
        let start = Date()
        store.snoozeNow = { start }
        let ws = store.addWorkspace(name: "work")
        let flagged = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let sticky = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        store.setFlag(true, forSession: flagged.id)
        store.snooze([flagged.id], until: start.addingTimeInterval(3600))
        store.setSidebarMode(.flagged)
        #expect(store.selectedSessionID == sticky.id)

        store.snoozeNow = { start.addingTimeInterval(7200) }
        store.sweepSnoozes()

        #expect(store.selectedSessionID == sticky.id)
    }

    @Test func aFollowedPageCompanionUnderASnoozedParentLeavesTheSelection() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let current = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        store.snooze([parent.id], until: Date().addingTimeInterval(3600))

        _ = try store.addPageCompanion(to: parent.id, overlay: HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil)),
                                       select: true).get()

        #expect(store.selectedSessionID == current.id)
    }

    @Test func aSessionAlreadyBlockedAtSnoozeTimeStaysHiddenUntilItsNextEpisode() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        _ = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let waiting = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        let blocked = AgentIndicator(status: .blocked)
        store.applyControlStatus(blocked, forSession: waiting.id)
        #expect(store.snooze([waiting.id], until: Date().addingTimeInterval(3600), mode: .whileBlocked))

        store.applyControlStatus(blocked, forSession: waiting.id)
        #expect(store.isSnoozeHidden(waiting))

        store.applyControlStatus(AgentIndicator(status: .idle), forSession: waiting.id)
        store.applyControlStatus(blocked, forSession: waiting.id)
        #expect(!store.isSnoozeHidden(waiting))
    }

    @Test func aCompanionAttachedAloneFollowsItsOriginParentsSnoozeAndEpisode() throws {
        let origin = makeStore()
        let parent = try #require(origin.addSession(toWorkspace: origin.addWorkspace(name: "work").id, cwd: "/a"))
        let companion = try origin.addCompanion(to: parent.id).get()
        let viewer = makeStore()
        let row = try addAttachedRow(to: viewer, workspace: viewer.addWorkspace(name: "view").id, origin: companion.id.uuidString)
        let mirror = { viewer.applyRemoteSnooze(origin.presentationSnooze(of: companion), forSession: row.id) }

        #expect(origin.snooze([parent.id], until: Date().addingTimeInterval(3600), mode: .whileBlocked))
        mirror()
        #expect(viewer.isSnoozeHidden(row))

        origin.applyControlStatus(AgentIndicator(status: .blocked), forSession: parent.id)
        mirror()
        #expect(!viewer.isSnoozeHidden(row))
        #expect(viewer.snoozeHoldsDelivery(row))

        origin.applyControlStatus(AgentIndicator(status: .idle), forSession: parent.id)
        mirror()
        #expect(viewer.isSnoozeHidden(row))

        #expect(origin.unsnooze([parent.id]))
        mirror()
        #expect(!viewer.isSnoozeHidden(row))
        #expect(!viewer.snoozeHoldsDelivery(row))
    }

    @Test func aCompanionGroupedHereButNotOnItsOriginKeepsItsParentHereInViewAcrossARelaunch() throws {
        let origin = makeStore()
        let originWork = origin.addWorkspace(name: "work").id
        let parent = try #require(origin.addSession(toWorkspace: originWork, cwd: "/a"))
        let loose = try #require(origin.addSession(toWorkspace: originWork, cwd: "/b"))
        let viewer = makeStore()
        let view = viewer.addWorkspace(name: "view").id
        let parentRow = try addAttachedRow(to: viewer, workspace: view, origin: parent.id.uuidString)
        let looseRow = try addAttachedRow(to: viewer, workspace: view, origin: loose.id.uuidString)
        try viewer.moveCompanion(looseRow.id, under: parentRow.id).get()

        #expect(origin.snooze([parent.id], until: Date().addingTimeInterval(3600)))
        viewer.applyRemoteSnooze(origin.presentationSnooze(of: parent), forSession: parentRow.id)
        viewer.applyRemoteSnooze(origin.presentationSnooze(of: loose), forSession: looseRow.id)
        #expect(viewer.snoozeHiddenIDs().isEmpty)
        #expect(viewer.snoozeHoldsDelivery(parentRow))

        let relaunched = makeStore()
        relaunched.restore(from: viewer.snapshot(), launchRestore: true)
        #expect(relaunched.snoozeHiddenIDs().isEmpty)
        #expect(!relaunched.snoozeHoldsDelivery(try #require(relaunched.session(withID: looseRow.id))))
    }

    @Test func aQuietParentShownAsContextForAShowingCompanionStillHoldsItsOwnDelivery() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        _ = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        let companion = try store.addCompanion(to: parent.id).get()
        let until = Date().addingTimeInterval(3600)
        #expect(store.snooze([parent.id], until: until, mode: .quiet))
        #expect(store.snooze([companion.id], until: until, mode: .whileBlocked))
        parent.unseenCount = 2
        companion.unseenCount = 1

        store.applyControlStatus(AgentIndicator(status: .blocked), forSession: parent.id)
        store.applyControlStatus(AgentIndicator(status: .blocked), forSession: companion.id)

        #expect(!store.isSnoozeHidden(parent))
        #expect(store.attentionSessions.map(\.id) == [companion.id])
        #expect(store.countedUnseen([parent, companion]) == 1)
    }

    @Test func aSelectedCompanionWhoseShowingSnoozeEndsFirstStaysUntilLeftUnderItsQuietParent() throws {
        let store = makeStore()
        let start = Date()
        store.snoozeNow = { start }
        let ws = store.addWorkspace(name: "work")
        let other = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        let companion = try store.addCompanion(to: parent.id).get()
        #expect(store.snooze([parent.id], until: start.addingTimeInterval(4 * 3600), mode: .quiet))
        #expect(store.snooze([companion.id], until: start.addingTimeInterval(3600), mode: .whileBlocked))
        store.applyControlStatus(AgentIndicator(status: .blocked), forSession: companion.id)
        store.selectSession(companion.id)

        store.snoozeNow = { start.addingTimeInterval(5400) }
        store.sweepSnoozes()

        #expect(store.selectedSessionID == companion.id)
        #expect(!store.isSnoozeHidden(companion))
        #expect(store.snoozeHoldsDelivery(companion))
        store.selectSession(other.id)
        #expect(store.isSnoozeHidden(companion))
    }
}
