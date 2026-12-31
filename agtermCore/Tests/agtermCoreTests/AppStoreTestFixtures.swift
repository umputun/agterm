import Foundation
import Testing
@testable import agtermCore

extension DaemonProbe {
    static func running(_ pid: Int32, started: Int64 = 1) -> DaemonProbe {
        .running(leader: DaemonShell(pid: pid, started: started))
    }
}

/// A store backed by a throwaway temp directory so mutation-time saves never
/// touch the real Application Support path. PersistenceStore creates the
/// directory lazily on first write.
@MainActor func makeStore(events: ((ControlEventDraft) -> Void)? = nil) -> AppStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
    return AppStore(persistence: PersistenceStore(directory: dir), controlEventSink: events)
}

@MainActor func makeHeadlessSession(split: Bool) -> (store: AppStore, session: Session) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
    let store = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil, headless: true)
    let workspace = store.addWorkspace(name: "server")
    let session = store.addSession(toWorkspace: workspace.id, cwd: "/srv")!
    session.daemonBackedPanes = [session.paneIdentity]
    if split {
        session.hasSplit = true
        session.daemonBackedPanes.insert(session.splitPaneIdentity!)
    }
    return (store, session)
}

/// The same throwaway store, plus the Open Recent store it records closes into and the persistence it
/// writes through, for the paths that read back what a close or a restore persisted.
@MainActor func makeStoreWithRecentClosed() -> (AppStore, RecentClosedStore, PersistenceStore) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
    let recentClosed = RecentClosedStore(directory: dir)
    let persistence = PersistenceStore(directory: dir)
    return (AppStore(persistence: persistence, recentClosedStore: recentClosed), recentClosed, persistence)
}

@MainActor func addPageRow(to store: AppStore, workspace: UUID, overlay: HtmlOverlay, cwd: String = "/page",
                           backgroundColor: String? = nil) throws -> Session {
    let page = try #require(store.addSession(toWorkspace: workspace, cwd: cwd, content: .page))
    #expect(store.openHtmlOverlay(page.id, pane: nil, overlay: overlay, sizePercent: nil, backgroundColor: backgroundColor) == nil)
    return page
}

@MainActor struct CompanionGroup {
    let store: AppStore
    let work: Workspace
    let personal: Workspace
    let parent: Session
    let first: Session
    let second: Session
    let after: Session

    init() throws {
        store = makeStore()
        work = store.addWorkspace(name: "work")
        personal = store.addWorkspace(name: "personal")
        guard let parent = store.addSession(toWorkspace: work.id, cwd: "/parent"),
              let after = store.addSession(toWorkspace: work.id, cwd: "/after") else { throw CompanionGroupFailure.setup }
        self.parent = parent
        self.after = after
        first = try store.addCompanion(to: parent.id, options: CompanionOptions(cwd: "/first")).get()
        second = try store.addCompanion(to: parent.id, options: CompanionOptions(cwd: "/second")).get()
    }

    var order: [UUID] { store.workspaces[0].sessions.map(\.id) }
}

enum CompanionGroupFailure: Error {
    case setup
}

@MainActor
final class RecordingAttachLines: RemoteAttachLines {
    var panes: [(daemon: String, local: UUID)] = []
    var paneClaims: [Bool] = []
    var scratches: [String] = []
    var scratchLocals: [UUID] = []
    var scratchReclaims: [String?] = []

    func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String {
        paneAttach(origin, daemon: daemon, local: local, claim: false)
    }

    func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID, claim: Bool) -> String {
        panes.append((daemon, local))
        paneClaims.append(claim)
        return "attach-pane \(daemon)"
    }

    func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String {
        scratchAttach(origin, daemon: daemon, local: local, reclaim: nil)
    }

    func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID, reclaim: String?) -> String {
        scratches.append(daemon)
        scratchLocals.append(local)
        scratchReclaims.append(reclaim)
        return "attach-scratch \(daemon)"
    }
}

final class SpySurface: PaneRoleMutableSurface {
    var teardownCount = 0
    var promotedCount = 0
    var assignedRoles: [SwappablePaneRole] = []
    var paneToken: String
    lazy var progressToken: String = paneToken.isEmpty ? "overlay-\(UUID().uuidString)" : paneToken
    var backedByZmx: Bool
    /// Defaults to a live terminal, the state a surface parked in a session slot reaches a beat later; the
    /// stranded-slot cases set it false.
    var isRealized = true
    var childExitHeld = false
    init(paneToken: String = "", backedByZmx: Bool = false) {
        self.paneToken = paneToken
        self.backedByZmx = backedByZmx
    }
    var onTeardown: (() -> Void)?
    func teardown() {
        teardownCount += 1
        onTeardown?()
    }
    func promoteToPrimaryPane() { promotedCount += 1 }
    func setPaneRole(_ role: SwappablePaneRole) { assignedRoles.append(role) }
}

let attachedEndpoint = ControlZmxEndpoint(executable: "/bin/zmx", socketDirectory: "/tmp/zmx")

@MainActor func addAttachedRow(to store: AppStore, workspace: UUID, host: String = "box", origin: String = "o1",
                               page: Bool = false, split: Bool = false, catalogOwned: Bool = false, version: Int? = 1,
                               cwd: String = "/a") throws -> Session {
    let row = try #require(store.addSession(toWorkspace: workspace, cwd: cwd, remoteHost: host, remoteSessionID: origin,
                                            content: page ? .page : .terminal))
    var daemons: [UUID: String] = page ? [:] : [row.paneIdentity: ZmxSupport.daemonName(for: UUID())]
    if split {
        let splitPane = UUID()
        row.createSplitTerminal(id: splitPane)
        row.hasSplit = true
        daemons[splitPane] = ZmxSupport.daemonName(for: UUID())
    }
    store.bindRemote(RemoteBinding(remoteSessionID: origin, daemonsByLocalPane: daemons, presentationVersion: version,
                                   origin: RemoteBinding.Origin(host: host, endpoint: attachedEndpoint, sessionName: origin),
                                   catalogOwned: catalogOwned),
                     forSession: row.id)
    return row
}
