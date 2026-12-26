import Testing
@testable import AgtermServerKit
import agtermCore

struct ServerCommandPolicyTests {
    private static let refusedByDesign: [String: Set<Command>] = [
        "Mac view state of a server window": [
            .sessionBackground, .sessionCollapse, .sessionExpand, .workspaceFocus, .workspaceFilter,
            .sessionDetach, .sessionReattach, .workspaceDetach, .workspaceReattach, .workspaceCollapse, .workspaceExpand,
            .windowRemoteDismiss, .windowRemoteReconnect,
        ],
        "Mac selection and clipboard": [.sessionCopy, .sessionPaste, .sessionSelectAll, .sessionSearch, .sessionOverlayCopy, .sessionOverlayText],
        "needs the daemon to report bracketed paste mode": [.sessionPasteText],
        "moves what a Mac shows": [.sessionFocus, .sessionSelect, .sessionGo, .sessionLead, .sessionResize, .workspaceSelect, .workspaceGo],
        "Finder on the Mac": [.sessionReveal],
        "pages render on a viewing device": [.sessionOverlayPage],
        "Mac app relaunch": [.restoreMode, .restoreCapture, .restoreClear, .zmxReset, .sessionRestore],
        "the Mac app's own updater": [.updateCheck],
        "makes a Mac viewer": [.zmxAttach, .zmxAttachGroup, .sessionRemoteNew],
        "a viewer's stream to its origin": [.sessionReconnect],
        "UI-test seam": [.debugAppearance],
        "no remotes.conf on a server": [.remoteList],
        "deferred to docs/backlog/server-user-event-hooks.md": [.hooksList, .hooksReload],
    ]

    @MainActor
    @Test func hostWithoutUIActionsInheritsUnsupportedResponse() throws {
        let host = try ServerHarness()
        let actions: any ControlActions = host.actions
        #expect(actions.runAction(.toggleSplit) == ControlResponse(ok: false, error: ControlActionsUnsupported.message("action.run")))
    }

    @Test func everyCommandIsServedWindowOnlyOrRefusedByDesign() {
        let misclassified = Command.allCases.filter { command in
            let places = [ServerCommandPolicy.served.contains(command), HeadlessCommandPolicy.physicalWindowRefusal(command) != nil]
                + Self.refusedByDesign.values.map { $0.contains(command) }
            return places.count { $0 } != 1
        }

        #expect(misclassified.map(\.rawValue) == [])
    }
}
