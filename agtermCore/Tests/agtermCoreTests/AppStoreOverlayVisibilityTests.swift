import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreOverlayVisibilityTests {
    private final class Events {
        var kinds: [ControlEventKind] = []
        var treeChanges: Int { kinds.filter { $0 == .treeChanged }.count }
    }

    private struct Fixture {
        let store: AppStore
        let session: Session
        let events: Events
    }

    private func makeFixture() throws -> Fixture {
        let events = Events()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir),
                             controlEventSink: { events.kinds.append($0.kind) }, paneFinalizer: nil)
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        session.isSplit = true
        session.hasSplit = true
        session.splitSurface = SpySurface()
        return Fixture(store: store, session: session, events: events)
    }

    private func openCover(_ fixture: Fixture, page: Bool) {
        if page {
            let overlay = HtmlOverlay(source: .file(path: "/tmp/cover.html", grantRoot: nil))
            #expect(fixture.store.openHtmlOverlay(fixture.session.id, pane: nil, overlay: overlay, sizePercent: nil) == nil)
        } else {
            #expect(fixture.store.openOverlay(fixture.session.id, command: "revdiff"))
        }
    }

    private func openOnPane(_ fixture: Fixture, _ pane: OverlayPane, page: Bool) {
        if page {
            let overlay = HtmlOverlay(source: .file(path: "/tmp/\(pane.rawValue).html", grantRoot: nil))
            #expect(fixture.store.openHtmlOverlay(fixture.session.id, pane: pane, overlay: overlay, sizePercent: nil) == nil)
        } else {
            #expect(fixture.store.openPaneOverlay(fixture.session.id, pane: pane, command: "htop") == nil)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func aPaneOpenerDrawsAboveTheSessionCoverUntilItCloses(coverIsPage: Bool, openerIsPage: Bool) throws {
        let fixture = try makeFixture()
        let session = fixture.session
        openCover(fixture, page: coverIsPage)

        openOnPane(fixture, .left, page: openerIsPage)
        #expect(session.hiddenOverlayNames == ["session"])
        #expect(session.coverOverlayActive)
        #expect(!session.overlayHidden, "the user's own hidden bit is untouched")
        #expect(session.visibleCover == .focusedPane)

        #expect(fixture.store.closePaneOverlay(session.id, pane: .left))
        #expect(session.hiddenOverlayNames.isEmpty)
        #expect(session.visibleCover == .session)
    }

    @Test func revealingTheSessionOverlayShowsOnlyThatSlot() throws {
        let fixture = try makeFixture()
        let session = fixture.session
        openCover(fixture, page: false)
        openOnPane(fixture, .left, page: true)
        #expect(fixture.store.setOverlaysHidden(session.id, pane: nil, hidden: true) == nil)
        let before = fixture.events.treeChanges

        #expect(fixture.store.revealSessionOverlay(session.id))

        #expect(session.coverOverlayVisible)
        #expect(session.hiddenOverlayNames == ["left"])
        #expect(fixture.events.treeChanges == before + 1)
    }

    @Test func theUsersToggleLeavesAnOverlayBehindTheScratchAlone() throws {
        let fixture = try makeFixture()
        let session = fixture.session, store = fixture.store
        openOnPane(fixture, .left, page: false)
        store.toggleScratch(session.id)
        #expect(session.displayedOverlaySlots.isEmpty)
        openOnPane(fixture, .scratch, page: true)

        store.toggleDisplayedOverlays(session.id)
        #expect(session.hiddenOverlayNames == ["scratch"])
        #expect(!session.displayedOverlayShown && session.displayedOverlayHidden)
        store.toggleDisplayedOverlays(session.id)
        #expect(session.hiddenOverlayNames.isEmpty)
    }

    @Test func showingASessionOverlayKeptDownBehindTheScratchDrawsIt() throws {
        let fixture = try makeFixture()
        let session = fixture.session, store = fixture.store
        openCover(fixture, page: false)
        openOnPane(fixture, .left, page: false)
        store.toggleScratch(session.id)
        #expect(!session.displayedOverlayShown)

        store.toggleDisplayedOverlays(session.id)
        #expect(session.coverOverlayVisible && session.displayedOverlayShown)
        store.toggleDisplayedOverlays(session.id)
        #expect(!session.coverOverlayVisible && !session.overlayHidden(.left))
    }

    @Test func theUsersToggleLeavesAnOverlayInAHiddenSplitAloneWhileTheCommandTakesBoth() throws {
        let fixture = try makeFixture()
        let session = fixture.session, store = fixture.store
        session.splitFocused = false
        openOnPane(fixture, .left, page: true)
        openOnPane(fixture, .right, page: true)
        store.setOverlaysHidden(session.id, pane: .left, hidden: true)
        store.toggleSplit(session.id)
        #expect(session.renderedPanes == [.left])

        store.toggleDisplayedOverlays(session.id)
        #expect(!session.overlayHidden(.left) && !session.overlayHidden(.right))

        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .toggle) == nil)
        #expect(session.overlayHidden(.left) && session.overlayHidden(.right))
    }

    @Test func theUsersToggleIgnoresAPageShownOnAnotherMac() throws {
        let fixture = try makeFixture()
        let session = fixture.session, store = fixture.store
        let page = HtmlOverlay(source: .file(path: "/tmp/remote.html", grantRoot: nil))
        session.remoteOverlays.reserve(RemoteOverlaySlot(job: page.id.uuidString, pane: .right, owner: 1, sizePercent: nil,
                                                         page: RemotePage(overlay: page, token: "offer", claimDeadline: Date())))
        #expect(session.displayedOverlaySlots.isEmpty && !session.displayedOverlayShown)

        openOnPane(fixture, .left, page: true)
        store.setOverlaysHidden(session.id, pane: .left, hidden: true)
        #expect(!session.displayedOverlayShown)
        store.toggleDisplayedOverlays(session.id)
        #expect(!session.overlayHidden(.left))
        #expect(session.remoteOverlays.slot(.right)?.page?.effectiveHidden == false)
    }

    @Test func aFindInTheSplitHidesWithItAndUnderAScratchPageAndReturns() throws {
        let fixture = try makeFixture()
        let session = fixture.session, store = fixture.store
        session.splitFocused = false
        session.searchActive = true
        session.searchNeedle = "needle"
        session.searchSurface = session.splitSurface
        #expect(!session.searchSurfaceCovered)

        store.toggleSplit(session.id)
        #expect(session.searchSurfaceCovered)
        store.toggleSplit(session.id)
        #expect(!session.searchSurfaceCovered)

        store.toggleScratch(session.id)
        openOnPane(fixture, .scratch, page: true)
        #expect(session.searchSurfaceCovered)
        store.toggleScratch(session.id)
        #expect(!session.searchSurfaceCovered)
        #expect(session.searchActive && session.searchNeedle == "needle")
    }

    // regression: hiding or closing the unfocused pane's overlay refocused the active pane and stole Find's keys.
    @Test func theOtherPanesOverlayNeverChangesTheVisibleCover() throws {
        let fixture = try makeFixture()
        let session = fixture.session
        let id = session.id
        session.splitFocused = false
        #expect(fixture.store.openPaneOverlay(id, pane: .right, command: "htop") == nil)
        #expect(session.visibleCover == nil)

        fixture.store.setOverlaysHidden(id, pane: .right, hidden: true)
        #expect(session.visibleCover == nil)
        fixture.store.setOverlaysHidden(id, pane: .right, hidden: false)
        #expect(session.visibleCover == nil)
        #expect(fixture.store.closePaneOverlay(id, pane: .right))
        #expect(session.visibleCover == nil)

        #expect(fixture.store.openPaneOverlay(id, pane: .left, command: "htop") == nil)
        #expect(session.visibleCover == .focusedPane)
        fixture.store.setOverlaysHidden(id, pane: .left, hidden: true)
        #expect(session.visibleCover == nil)
    }
}
