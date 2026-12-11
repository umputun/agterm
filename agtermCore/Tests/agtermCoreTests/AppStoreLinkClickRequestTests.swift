import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreLinkClickRequestTests {
    static let remoteLeft = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    static let remoteRight = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!

    let store = AppStore(persistence: PersistenceStore(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")))

    private func attached(mode: PresentationMode = .presenter, mapSplit: Bool = true) throws -> Session {
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/tmp", remoteHost: "buildbox"))
        store.toggleSplit(session.id)
        var daemons = [session.paneIdentity: ZmxSupport.daemonName(for: Self.remoteLeft)]
        if mapSplit, let local = session.splitPaneIdentity { daemons[local] = ZmxSupport.daemonName(for: Self.remoteRight) }
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: daemons, presentationVersion: 1),
                         forSession: session.id)
        store.setRemoteMode(mode, forSession: session.id)
        return session
    }

    private func click(_ session: Session, pane: UUID?) -> RemoteLinkClick {
        RemoteLinkClick(raw: "src/a.py:3", session: session.id, pane: pane, mode: .overlay75)
    }

    @Test func aClickInAnAttachedPaneTravelsWithTheOriginsPaneIdentity() throws {
        let session = try attached()

        let left = store.linkClickRequest(click(session, pane: session.paneIdentity), originSupportsClick: true, hidden: false)
        let right = store.linkClickRequest(click(session, pane: session.splitPaneIdentity), originSupportsClick: true,
                                           hidden: false)

        #expect(try left.get() == PresentationLinkClick(raw: "src/a.py:3", pane: Self.remoteLeft, mode: .overlay75))
        #expect(try right.get().pane == Self.remoteRight)
    }

    @Test func aMirrorLeadingTheClickedPaneForwardsOnlyToAnOriginTakingLeads() throws {
        let mirror = try attached(mode: .mirror)
        lead(.leader, pane: mirror.paneIdentity)
        let left = click(mirror, pane: mirror.paneIdentity)

        #expect(try store.linkClickRequest(left, originSupportsClick: true, hidden: false, originTakesLeads: true).get().pane
            == Self.remoteLeft)
        #expect(store.linkClickRequest(left, originSupportsClick: true, hidden: false) == .failure(.notPresenter))
        #expect(store.linkClickRequest(click(mirror, pane: mirror.splitPaneIdentity), originSupportsClick: true, hidden: false,
                                       originTakesLeads: true) == .failure(.notPresenter))
    }

    private func lead(_ role: ZmxLeadRole, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: pane)
        }
    }
}
