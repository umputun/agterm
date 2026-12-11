import Foundation
import Testing
@testable import agtermCore

@MainActor
final class WindowLibrarySessionLinkTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-links-\(UUID().uuidString)")
    private let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")

    deinit { try? FileManager.default.removeItem(at: directory) }

    private func row(_ store: AppStore, host: String? = nil) throws -> Session {
        try #require(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp", remoteHost: host))
    }

    private func bind(_ row: Session, in store: AppStore, id: UUID, endpoint: ControlZmxEndpoint? = nil, origin: Bool = true) {
        store.bindRemote(RemoteBinding(remoteSessionID: id.uuidString,
                                       daemonsByLocalPane: [row.paneIdentity: ZmxSupport.daemonName(for: UUID())],
                                       presentationVersion: 1,
                                       origin: origin ? .init(host: "buildbox", endpoint: endpoint ?? self.endpoint,
                                                              sessionName: id.uuidString) : nil), forSession: row.id)
    }

    @Test func localLinksCrossWindowsButRejectMissingClosingAndNonShellOrigins() throws {
        let library = WindowLibrary(directory: directory)
        let first = try #require(library.activeWindowID)
        let store = try #require(library.store(for: first))
        let clicked = try row(store)
        let second = library.newWindow()
        let other = try #require(library.store(for: second.id))
        let target = try row(other)
        for origin in [LinkPolicy.ClickOrigin.pane(clicked.id), .remotePane(clicked.id), .scratch(clicked.id)] {
            #expect(library.sessionLinkTarget(target.id, from: origin, pane: clicked.paneIdentity)
                    == SessionLinkTarget(windowID: second.id, sessionID: target.id))
            #expect(library.sessionLinkTarget(UUID(), from: origin, pane: clicked.paneIdentity) == nil)
        }
        for origin in [LinkPolicy.ClickOrigin.hud, .programOverlay, .quick, .pane(UUID()), .scratch(UUID()), .remotePane(UUID())] {
            #expect(library.sessionLinkTarget(target.id, from: origin, pane: clicked.paneIdentity) == nil)
        }
        #expect(other.softCloseSession(target.id))
        #expect(library.sessionLinkTarget(target.id, from: .pane(clicked.id), pane: clicked.paneIdentity) == nil)
        let closed = try row(other)
        library.closeWindow(second.id)
        #expect(library.sessionLinkTarget(closed.id, from: .pane(clicked.id), pane: clicked.paneIdentity) == nil)
    }

    @Test func originMatchingRequiresOneLiveRowWithTheSameHostAndEndpoint() throws {
        let library = WindowLibrary(directory: directory)
        let first = try #require(library.activeWindowID)
        let store = try #require(library.store(for: first))
        let clicked = try row(store, host: "buildbox")
        bind(clicked, in: store, id: UUID())
        let id = UUID()
        let other = try #require(library.store(for: library.newWindow().id))
        let wrongHost = try row(other, host: "otherbox")
        bind(wrongHost, in: other, id: id)
        let wrongEndpoint = try row(other, host: "buildbox")
        bind(wrongEndpoint, in: other, id: id, endpoint: .init(executable: "/other/zmx", socketDirectory: "/other"))
        let noOrigin = try row(other, host: "buildbox")
        bind(noOrigin, in: other, id: id, origin: false)
        let unbound = try row(other, host: "buildbox")
        #expect(!wrongHost.showsOriginSession(id.uuidString, host: "buildbox", endpoint: endpoint))
        #expect(!wrongEndpoint.showsOriginSession(id.uuidString, host: "buildbox", endpoint: endpoint))
        #expect(!noOrigin.showsOriginSession(id.uuidString, host: "buildbox", endpoint: endpoint))
        #expect(!unbound.showsOriginSession(id.uuidString, host: "buildbox", endpoint: endpoint))
        #expect(library.sessionLinkTarget(id, from: .pane(clicked.id), pane: clicked.paneIdentity) == nil)
        let target = try row(other, host: "buildbox")
        bind(target, in: other, id: id)
        #expect(target.showsOriginSession(id.uuidString, host: "buildbox", endpoint: endpoint))
        #expect(!target.showsOriginSession(UUID().uuidString, host: "buildbox", endpoint: endpoint))
        #expect(library.sessionLinkTarget(id, from: .pane(clicked.id), pane: clicked.paneIdentity) != nil)
        let duplicate = try row(store, host: "buildbox")
        bind(duplicate, in: store, id: id)
        #expect(library.sessionLinkTarget(id, from: .pane(clicked.id), pane: clicked.paneIdentity) == nil)
        #expect(store.softCloseSession(duplicate.id))
        #expect(library.sessionLinkTarget(id, from: .pane(clicked.id), pane: clicked.paneIdentity) != nil)
    }
}
