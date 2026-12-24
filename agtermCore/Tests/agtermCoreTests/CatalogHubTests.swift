import Foundation
import Testing
@testable import agtermCore

enum CatalogFixture {
    static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")
    static let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)
    static let catalog = UUID()

    static func pane(_ id: UUID = UUID(), daemon: String? = nil) -> CatalogPane {
        CatalogPane(identity: id, daemon: daemon ?? "agterm-\(id.uuidString)", endpoint: endpoint)
    }

    static func session(_ id: UUID = UUID(), name: String = "s", panes: [CatalogPane]? = nil, cwd: String = "/home",
                        ended: Bool = false, parent: UUID? = nil) -> CatalogSession {
        let panes = panes ?? [CatalogFixture.pane()]
        let fields = CatalogSessionFields(id: id, name: name, parent: parent, cwd: cwd, primary: panes.first?.identity ?? UUID(),
                                          axis: panes.count > 1 ? "vertical" : nil, shown: panes.count > 1,
                                          lifecycle: ended ? .ended : .live)
        return CatalogSession(fields: fields, panes: panes)
    }

    static func pageRow(_ id: UUID = UUID(), name: String = "page", parent: UUID? = nil) -> CatalogSession {
        let fields = CatalogSessionFields(id: id, name: name, parent: parent, cwd: "/home", primary: id, axis: nil, shown: false,
                                          lifecycle: .live, page: CatalogPage(kind: "url", identity: "example.com", endpoint: endpoint))
        return CatalogSession(fields: fields, panes: [])
    }

    static func fullFrame() throws -> CatalogSnapshot {
        let sessions = (0..<1500).map { session(name: "session \($0) " + String(repeating: "x", count: 100)) }
        let perSession = try JSONEncoder().encode(snapshot([CatalogWorkspace(id: UUID(), name: "w", sessions: sessions)])).count / 1500
        var full = snapshot([CatalogWorkspace(id: UUID(), name: "w", sessions: Array(sessions.prefix(CatalogCodec.maxFrameBytes / perSession)))])
        while (try? CatalogCodec.encode(.snapshot(full))) == nil { full.workspaces[0].sessions.removeLast() }
        let slack = try CatalogCodec.maxFrameBytes - CatalogCodec.encode(.snapshot(full)).count
        full.workspaces[0].sessions[0].fields.name += String(repeating: "y", count: slack)
        return full
    }

    static func snapshot(_ workspaces: [CatalogWorkspace]) -> CatalogSnapshot {
        CatalogSnapshot(epoch: "e1", rev: 0, catalogID: catalog, versions: versions, workspaces: workspaces)
    }

    static func transitions() -> [(String, [CatalogWorkspace], [CatalogWorkspace])] {
        let a = CatalogFixture.session(name: "a"), b = CatalogFixture.session(name: "b"), c = CatalogFixture.session(name: "c")
        let left = CatalogFixture.pane(), right = CatalogFixture.pane()
        let split = CatalogFixture.session(panes: [left, right])
        var swapped = split
        swapped.fields.primary = right.identity
        swapped.normalize()
        var renamed = a
        renamed.fields.name = "renamed"
        var ended = a
        ended.fields.lifecycle = .ended
        ended.panes = []
        var moved = a
        moved.fields.cwd = "/tmp"
        let w1 = UUID(), w2 = UUID()
        return [
            ("first workspace", [], [CatalogWorkspace(id: w1, name: "w1", sessions: [a])]),
            ("workspace renamed", [CatalogWorkspace(id: w1, name: "w1", sessions: [])], [CatalogWorkspace(id: w1, name: "dev", sessions: [])]),
            ("workspace removed with its sessions", [CatalogWorkspace(id: w1, name: "w1", sessions: [a]), CatalogWorkspace(id: w2, name: "w2", sessions: [])],
             [CatalogWorkspace(id: w2, name: "w2", sessions: [])]),
            ("workspaces reordered", [CatalogWorkspace(id: w1, name: "w1", sessions: []), CatalogWorkspace(id: w2, name: "w2", sessions: [])],
             [CatalogWorkspace(id: w2, name: "w2", sessions: []), CatalogWorkspace(id: w1, name: "w1", sessions: [])]),
            ("session added in the middle", [CatalogWorkspace(id: w1, name: "w1", sessions: [a, c])], [CatalogWorkspace(id: w1, name: "w1", sessions: [a, b, c])]),
            ("sessions reordered", [CatalogWorkspace(id: w1, name: "w1", sessions: [a, b, c])], [CatalogWorkspace(id: w1, name: "w1", sessions: [c, a, b])]),
            ("session moved to another workspace", [CatalogWorkspace(id: w1, name: "w1", sessions: [a, b]), CatalogWorkspace(id: w2, name: "w2", sessions: [c])],
             [CatalogWorkspace(id: w1, name: "w1", sessions: [b]), CatalogWorkspace(id: w2, name: "w2", sessions: [a, c])]),
            ("session moved into a new workspace", [CatalogWorkspace(id: w1, name: "w1", sessions: [a, b])],
             [CatalogWorkspace(id: w1, name: "w1", sessions: [b]), CatalogWorkspace(id: w2, name: "w2", sessions: [a])]),
            ("session renamed and its cwd changed", [CatalogWorkspace(id: w1, name: "w1", sessions: [a])],
             [CatalogWorkspace(id: w1, name: "w1", sessions: [{ var s = renamed; s.fields.cwd = moved.fields.cwd; return s }()])]),
            ("split added", [CatalogWorkspace(id: w1, name: "w1", sessions: [CatalogFixture.session(split.id, panes: [left])])],
             [CatalogWorkspace(id: w1, name: "w1", sessions: [split])]),
            ("split closed", [CatalogWorkspace(id: w1, name: "w1", sessions: [split])],
             [CatalogWorkspace(id: w1, name: "w1", sessions: [CatalogFixture.session(split.id, panes: [left])])]),
            ("panes swapped", [CatalogWorkspace(id: w1, name: "w1", sessions: [split])], [CatalogWorkspace(id: w1, name: "w1", sessions: [swapped])]),
            ("session ended", [CatalogWorkspace(id: w1, name: "w1", sessions: [a])], [CatalogWorkspace(id: w1, name: "w1", sessions: [ended])]),
            ("pane daemon changed", [CatalogWorkspace(id: w1, name: "w1", sessions: [CatalogFixture.session(a.id, panes: [CatalogFixture.pane(left.identity, daemon: "old")])])],
             [CatalogWorkspace(id: w1, name: "w1", sessions: [CatalogFixture.session(a.id, panes: [CatalogFixture.pane(left.identity, daemon: "new")])])]),
            ("everything at once", [CatalogWorkspace(id: w1, name: "w1", sessions: [a, b, split]), CatalogWorkspace(id: w2, name: "w2", sessions: [c])],
             [CatalogWorkspace(id: w2, name: "x", sessions: [swapped, c, a]), CatalogWorkspace(id: UUID(), name: "new", sessions: [CatalogFixture.session()])]),
        ]
    }
}

@MainActor
struct CatalogHubTests {
    private final class Sink: CatalogSink {
        var frames: [CatalogFrame] = []
        var closed: [CatalogHub.CloseReason] = []
        var accepts = true

        func offer(_ frame: CatalogFrame) -> Bool {
            guard accepts else { return false }
            frames.append(frame)
            return true
        }

        func close(_ reason: CatalogHub.CloseReason) { closed.append(reason) }

        var deltas: [(rev: Int, change: CatalogChange)] {
            frames.compactMap { frame in
                guard case .delta(_, let rev, let change) = frame else { return nil }
                return (rev, change)
            }
        }
    }

    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1000)
    }

    @Test func aChangeMadeBeforeSubscribingIsInTheSnapshotAndNeverRepeatedAsADelta() throws {
        var workspaces = [CatalogWorkspace(id: UUID(), name: "w", sessions: [])]
        let hub = CatalogHub(epoch: "e1", staleTimeout: 30) { CatalogFixture.snapshot(workspaces) }
        let early = Sink()
        try hub.subscribe(hello: CatalogHello(version: 1), sink: early, versions: CatalogFixture.versions)
        workspaces[0].sessions.append(CatalogFixture.session())
        let late = Sink()

        try hub.subscribe(hello: CatalogHello(version: 1), sink: late, versions: CatalogFixture.versions)

        guard case .snapshot(let snapshot) = late.frames.last else {
            Issue.record("no snapshot")
            return
        }
        #expect(snapshot.rev == 1)
        #expect(snapshot.workspaces == workspaces)
        #expect(late.deltas.isEmpty)
        #expect(early.deltas.map(\.rev) == [1])
    }

    // regression: a heartbeat late past the stale timeout dropped subscribers it had never given a ping to answer
    @Test func aLongGapBetweenHeartbeatsLeavesTheSubscriberAPingToAnswer() throws {
        let clock = Clock()
        let hub = CatalogHub(epoch: "e1", staleTimeout: 30, now: { clock.now }, source: { CatalogFixture.snapshot([]) })
        let sink = Sink()
        let id = try hub.subscribe(hello: CatalogHello(version: 1), sink: sink, versions: CatalogFixture.versions)

        clock.now += 60
        hub.heartbeat()
        #expect(sink.closed.isEmpty)
        hub.receive(.ack, from: id)
        clock.now += 60
        hub.heartbeat()

        #expect(sink.closed.isEmpty)
        #expect(sink.frames.filter { $0 == .ping }.count == 2)
    }

    private struct OlderViewer {
        var state: CatalogSnapshot?
        var gap = false

        mutating func take(_ frames: [CatalogFrame]) {
            for frame in frames {
                switch frame {
                case .snapshot(let snapshot):
                    state = snapshot
                case .delta(_, let rev, let change):
                    step(rev)
                    state?.apply(change)
                case .unknown(_, _, let rev?):
                    step(rev)
                default: break
                }
            }
        }

        private mutating func step(_ rev: Int) {
            guard let current = state?.rev else { return }
            if rev != current + 1 { gap = true }
            state?.rev = rev
        }
    }

    @Test func aViewerWithoutPageRowsOrPanelFollowsEveryRevisionAndNeverSeesEither() throws {
        let a = CatalogFixture.session(name: "a"), b = CatalogFixture.session(name: "b")
        let page = CatalogFixture.pageRow()
        let w1 = UUID(), w2 = UUID()
        var workspaces = [CatalogWorkspace(id: w1, name: "w1", sessions: [a, page, b]), CatalogWorkspace(id: w2, name: "w2", sessions: [])]
        var panel: CatalogPanel?
        let hub = CatalogHub(epoch: "e1", staleTimeout: 30) {
            var snapshot = CatalogFixture.snapshot(workspaces)
            snapshot.panel = panel
            return snapshot
        }
        let older = Sink(), newer = Sink(), phone = Sink()
        try hub.subscribe(hello: CatalogHello(version: 1), sink: older, versions: CatalogFixture.versions)
        try hub.subscribe(hello: CatalogHello(version: 1, pageRows: true), sink: newer, versions: CatalogFixture.versions)
        try hub.subscribe(hello: CatalogHello(version: 1, pageRows: true, panel: true), sink: phone, versions: CatalogFixture.versions)

        panel = CatalogPanel(page: UUID(), title: "limits.html", height: 170, reload: 0)
        hub.refresh()
        workspaces[0].sessions[1].fields.name = "docs"
        panel?.reload = 1
        hub.refresh()
        let c = CatalogFixture.session(name: "c")
        workspaces[0].sessions.insert(c, at: 2)
        hub.refresh()
        workspaces[0].sessions = [b, page, c, a]
        hub.refresh()
        workspaces[0].sessions.removeAll { $0.id == a.id }
        workspaces[1].sessions = [a]
        hub.refresh()
        workspaces[0].sessions.removeAll { $0.id == page.id }
        hub.refresh()

        var viewer = OlderViewer()
        viewer.take(older.frames)
        #expect(!viewer.gap)
        let lines = try older.frames.map { String(decoding: try CatalogCodec.encode($0), as: UTF8.self) }
        #expect(!lines.contains { $0.contains(page.id.uuidString) })
        #expect(viewer.state?.rev == hub.rev)
        #expect(viewer.state?.workspaces == CatalogHub.withoutPageRows(hub.snapshot()).workspaces)
        #expect(newer.deltas.contains { if case .sessionChanged(let fields) = $0.change { fields.page != nil } else { false } })
        for sink in [older, newer] {
            var follower = OlderViewer()
            follower.take(sink.frames)
            #expect(!follower.gap && follower.state?.rev == hub.rev)
            #expect(!sink.frames.contains { if case .delta(_, _, .panelChanged) = $0 { true } else { false } })
        }
        #expect(phone.deltas.map(\.rev) == Array(1...hub.rev))
        #expect(phone.deltas.compactMap { if case .panelChanged(let shown) = $0.change { shown?.reload } else { nil } } == [0, 1])
    }
}
