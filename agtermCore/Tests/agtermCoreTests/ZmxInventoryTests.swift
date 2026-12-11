import Foundation
import Testing
@testable import agtermCore

struct ZmxInventoryTests {
    private static let paneA = UUID(uuidString: "00000000-0000-0000-0000-0000000000aa")!
    private static let paneB = UUID(uuidString: "00000000-0000-0000-0000-0000000000bb")!
    private static let windowID = UUID(uuidString: "00000000-0000-0000-0000-0000000000c0")!
    private static let sessionID = UUID(uuidString: "00000000-0000-0000-0000-0000000000d0")!

    private static var nameA: String { ZmxSupport.daemonName(for: paneA) }
    private static var nameB: String { ZmxSupport.daemonName(for: paneB) }

    private static func claim(_ paneIdentity: UUID, pane: ZmxPaneRole = .left,
                              windowState: ZmxOwnerWindowState = .open,
                              pendingClose: Bool = false,
                              sessionID: UUID = ZmxInventoryTests.sessionID) -> ZmxPaneClaim {
        ZmxPaneClaim(paneIdentity: paneIdentity, pane: pane, pendingClose: pendingClose,
                     windowID: windowID, windowName: "window 1", windowState: windowState,
                     workspaceID: nil, workspaceName: "default",
                     sessionID: sessionID, sessionName: "build")
    }

    @Test func pruneTakesOnlyUnmatchedDetachedAppDaemons() {
        let observed = [
            ZmxSessionRecord(name: Self.nameA, clients: 0, leaderPID: 42),
            ZmxSessionRecord(name: Self.nameB, clients: 0, leaderPID: 43),
            ZmxSessionRecord(name: "notes", clients: 0, leaderPID: 7),
        ]
        let result = ZmxInventory.join(observed: observed, claims: [Self.claim(Self.paneB, pane: .right)],
                                       inventoryComplete: true)
        #expect(ZmxPrunePolicy.namesToPrune(result) == [Self.nameA])
    }

    @Test func pruneRefusesAnIncompleteInventoryRatherThanGuessing() {
        let observed = [ZmxSessionRecord(name: Self.nameA, clients: 0, leaderPID: 42)]
        let result = ZmxInventory.join(observed: observed, claims: [], inventoryComplete: false)
        #expect(ZmxPrunePolicy.namesToPrune(result) == nil)
    }

    @Test func pruneRefusesWhileAnyOwnershipIsConflicted() {
        let orphan = UUID(uuidString: "00000000-0000-0000-0000-0000000000ee")!
        let observed = [
            ZmxSessionRecord(name: Self.nameA, clients: 0, leaderPID: 42),
            ZmxSessionRecord(name: ZmxSupport.daemonName(for: orphan), clients: 0, leaderPID: 44),
        ]
        let result = ZmxInventory.join(
            observed: observed,
            claims: [Self.claim(Self.paneA), Self.claim(Self.paneA, pane: .right)],
            inventoryComplete: true)
        #expect(ZmxPrunePolicy.namesToPrune(result) == nil)
    }

    @Test func pruneLeavesAttachedAndUnreadableOrphansAlone() {
        let attached = UUID(uuidString: "00000000-0000-0000-0000-0000000000f1")!
        let unreadable = UUID(uuidString: "00000000-0000-0000-0000-0000000000f2")!
        let observed = [
            ZmxSessionRecord(name: ZmxSupport.daemonName(for: attached), clients: 2, leaderPID: 45),
            ZmxSessionRecord(name: ZmxSupport.daemonName(for: unreadable), clients: nil, leaderPID: nil),
        ]
        let result = ZmxInventory.join(observed: observed, claims: [], inventoryComplete: true)
        #expect(ZmxPrunePolicy.namesToPrune(result) == [])
    }
}
