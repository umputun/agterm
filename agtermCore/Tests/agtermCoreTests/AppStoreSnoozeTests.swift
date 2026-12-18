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

    @Test func aCompanionHiddenOnlyByItsParentActsOnTheParentsSnooze() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let hidden = try store.addCompanion(to: parent.id).get()
        let ownSnooze = try store.addCompanion(to: parent.id).get()
        let awake = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        #expect(store.snooze([parent.id], until: Date().addingTimeInterval(7200)))
        #expect(store.snooze([ownSnooze.id], until: Date().addingTimeInterval(3600)))

        #expect(store.snoozeOwner(of: hidden) === parent)
        #expect(store.snoozeOwner(of: ownSnooze) === ownSnooze)
        #expect(store.snoozeOwner(of: parent) === parent)
        #expect(store.snoozeOwner(of: awake) == nil)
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

    @Test(arguments: [nil, "box"])
    func aSessionAlreadyBlockedAtSnoozeTimeStaysHiddenUntilItsNextEpisode(host: String?) throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        _ = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let waiting = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b", remoteHost: host))
        let blocked = AgentIndicator(status: .blocked)
        store.applyControlStatus(blocked, forSession: waiting.id)
        #expect(store.snooze([waiting.id], until: Date().addingTimeInterval(3600), mode: .whileBlocked))

        store.applyControlStatus(blocked, forSession: waiting.id)
        #expect(store.isSnoozeHidden(waiting))

        store.applyControlStatus(AgentIndicator(status: .idle), forSession: waiting.id)
        store.applyControlStatus(blocked, forSession: waiting.id)
        #expect(!store.isSnoozeHidden(waiting))
    }

    @Test func aDroppedStreamDoesNotWakeAnAttachedSessionOnTheSameBlockedEpisode() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        _ = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let row = try addAttachedRow(to: store, workspace: ws.id)
        let blocked = PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil, changedAt: nil)
        store.setRemoteConnection(.connected, forSession: row.id)
        store.applyRemoteSnapshotStatus(blocked, forSession: row.id)
        #expect(store.snooze([row.id], until: Date().addingTimeInterval(3600), mode: .onBlocked))

        store.setRemoteConnection(.failed("lost"), forSession: row.id)
        store.setRemoteConnection(.connected, forSession: row.id)
        store.applyRemoteSnapshotStatus(blocked, forSession: row.id)
        #expect(store.isSnoozed(row))

        store.applyRemoteStatus(nil, forSession: row.id)
        store.applyRemoteStatus(blocked, forSession: row.id)
        #expect(!store.isSnoozed(row))
    }

    @Test func anAttachedSessionShownWhileBlockedHidesAgainWhenItsOriginEndsAfterADroppedStream() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let row = try addAttachedRow(to: store, workspace: ws.id)
        store.setRemoteConnection(.connected, forSession: row.id)
        #expect(store.snooze([row.id], until: Date().addingTimeInterval(3600), mode: .whileBlocked))
        store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil, changedAt: nil),
                                forSession: row.id)
        store.selectSession(local.id)

        store.setRemoteConnection(.failed("lost"), forSession: row.id)
        #expect(!store.snoozeHiddenIDs().contains(row.id))

        _ = store.remoteSessionEnded(forSession: row.id)
        #expect(store.snoozeHiddenIDs().contains(row.id))
    }

    @Test func aBlockWrittenOnThisMacWhileTheStreamIsDownWakesAnAttachedSession() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        _ = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let row = try addAttachedRow(to: store, workspace: ws.id)
        store.setRemoteConnection(.connected, forSession: row.id)
        #expect(store.snooze([row.id], until: Date().addingTimeInterval(3600), mode: .onBlocked))

        store.setRemoteConnection(.failed("lost"), forSession: row.id)
        store.applyControlStatus(AgentIndicator(status: .blocked), forSession: row.id)
        #expect(!store.isSnoozed(row))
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
