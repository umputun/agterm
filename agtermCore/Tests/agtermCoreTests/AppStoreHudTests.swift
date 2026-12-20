import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreHudTests {
    @Test func closingTheTargetPaneClosesItsHudButPreservesAnotherPanesHud() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        let splitIdentity = UUID()
        session.splitPaneIdentity = splitIdentity
        session.hasSplit = true
        session.isSplit = true
        store.openHud(session.id, spec: HudSpec(message: "split"),
                      size: HudPanelSize(widthPercent: 30, heightPercent: 8), paneIdentity: splitIdentity)

        store.closeSplit(session.id)
        #expect(!session.hudActive)

        session.splitPaneIdentity = UUID()
        session.hasSplit = true
        session.isSplit = true
        store.openHud(session.id, spec: HudSpec(message: "primary"),
                      size: HudPanelSize(widthPercent: 30, heightPercent: 8), paneIdentity: session.paneIdentity)
        store.closeSplit(session.id)
        #expect(session.hudActive)
        #expect(session.hudTargetPane == .left)
    }

    @MainActor
    private final class HudSink: PresentationSink {
        var frames: [PresentationFrame] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }
        func close(_ reason: PresentationHub.CloseReason) {}

        var huds: [PresentationHud?] {
            frames.compactMap { if case .hud(let hud) = $0.body { return .some(hud) } else { return nil } }
        }
        var snapshot: PresentationSnapshot? {
            frames.lazy.compactMap { if case .snapshot(let snapshot) = $0.body { snapshot } else { nil } }.first
        }
    }

    private static let start = Date(timeIntervalSince1970: 1_789_000_000)
    private static let size = HudPanelSize(widthPercent: 30, heightPercent: 8)

    private struct Mirrored {
        let store: AppStore
        let session: Session
        let hub: PresentationHub
        let sink: HudSink
    }

    private func measuredHud(_ spec: HudSpec, pane: PaneMetrics) throws -> (AppStore, Session) {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        store.openHud(session.id, spec: spec,
                      size: HudLayout.panelSize(for: spec, pane: pane))
        return (store, session)
    }

    private static let widePane = PaneMetrics(cellWidth: 8, cellHeight: 18, paneWidth: 1600, paneHeight: 1000,
                                              paddingWidth: 8, paddingHeight: 6)

    @Test func theTreeReportsStickyAndFrameAndAnOlderServersNodeDecodesToTheDefaults() throws {
        let caption = HudSpec(message: "caption", position: .topCenter, sticky: true, frame: false)
        let (store, _) = try measuredHud(caption, pane: Self.widePane)

        let node = try #require(store.controlTree().workspaces[0].sessions[0].hud)
        let older = try JSONDecoder().decode(ControlHudNode.self, from: Data(
            #"{"message":"m","spinner":"none","position":"center","hideAfter":0}"#.utf8))

        #expect(node.sticky)
        #expect(!node.frame)
        #expect(try JSONDecoder().decode(ControlHudNode.self, from: JSONEncoder().encode(node)) == node)
        #expect(!older.sticky)
        #expect(older.frame)
    }

    private func mirroredStore() throws -> Mirrored {
        let store = makeStore()
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        let sink = HudSink()
        try subscribe(sink, to: session, in: store, hub: hub, now: Self.start)
        return Mirrored(store: store, session: session, hub: hub, sink: sink)
    }

    private func subscribe(_ sink: HudSink, to session: Session, in store: AppStore, hub: PresentationHub,
                           now: Date) throws {
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: ["hud"], mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id, now: now) }
    }

    private func openAndPublish(_ message: String, hideAfter: Double? = nil, in store: AppStore,
                                session: Session, paneIdentity: UUID? = nil) {
        store.openHud(session.id, spec: HudSpec(message: message, hideAfter: hideAfter),
                      size: Self.size, paneIdentity: paneIdentity)
        store.publishHud(forSession: session.id, expiresAt: hideAfter.map { Self.start.addingTimeInterval($0) },
                         now: Self.start)
    }

    @Test func viewersOnlyInheritAnExplicitProgressResize() throws {
        let fix = try mirroredStore()
        let spec = HudSpec(message: "asking", sizePercent: 35, alignLeading: true, reservedRows: 3)
        let id = fix.session.id
        fix.store.openHud(id, spec: spec, size: Self.size)
        fix.store.publishHud(forSession: id, expiresAt: nil)
        let published = try #require(fix.store.presentationHud(of: fix.session, now: Self.start))
        #expect(published.spec.sizePercent == nil)
        #expect(published.spec.reservedRows == 0)
        #expect(fix.session.effectiveHudSpec == spec)
        fix.store.resizeOverlay(id, sizePercent: 55)
        fix.store.publishHudResize(forSession: id)
        #expect(fix.store.presentationHud(of: fix.session, now: Self.start)?.spec.sizePercent == 55)
    }

    @Test func aProgramOverlayReplacingTheHudPublishesAbsence() throws {
        let fix = try mirroredStore()
        let (store, session, sink) = (fix.store, fix.session, fix.sink)
        openAndPublish("deploying", in: store, session: session)

        #expect(store.openOverlay(session.id, command: "htop"))

        #expect(sink.huds.last == .some(nil))
    }
}
