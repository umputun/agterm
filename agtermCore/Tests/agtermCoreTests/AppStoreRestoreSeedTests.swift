import Foundation
import Testing
@testable import agtermCore

// The `launchRestore` seeding gate: which rebuild paths arm anything executable — a persisted
// `session.restore` override (copied into the transient pending slots the surface factories consume)
// or a captured `foregroundCommand`. An app-bootstrap restore arms both, a Recent Closed reopen only the
// override (`RecentClosedTests`); everything else defaults to arming nothing.
@MainActor
struct AppStoreRestoreSeedTests {
    private func snapshot(restore: String?, splitRestore: String?, isSplit: Bool) -> Snapshot {
        let session = SessionSnapshot(id: UUID(), customName: nil, cwd: "/a", isSplit: isSplit,
                                      restoreCommand: restore, splitRestoreCommand: splitRestore)
        return Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [session])])
    }

    @Test func bootstrapRestoreSeedsBothPanesForAShownSplit() {
        let store = makeStore()
        store.restore(from: snapshot(restore: "claude --resume abc", splitRestore: "tail -f /var/log/x",
                                     isSplit: true),
                      launchRestore: true)
        let session = store.workspaces[0].sessions[0]
        #expect(session.pendingRestoreCommand == "claude --resume abc")
        #expect(session.pendingSplitRestoreCommand == "tail -f /var/log/x")
        // the persisted fields are populated too, and stay populated — the override is sticky.
        #expect(session.restoreCommand == "claude --resume abc")
        #expect(session.splitRestoreCommand == "tail -f /var/log/x")
    }

    @Test func bootstrapRestoreDropsAHiddenSplitsOverrideEntirely() {
        // a split hidden at quit is not rebuilt, so its pin describes a pane that no longer exists:
        // `tree` would report a value `--pane right` cannot clear, and a fresh split would inherit it.
        let store = makeStore()
        store.restore(from: snapshot(restore: "claude --resume abc", splitRestore: "tail -f /var/log/x",
                                     isSplit: false),
                      launchRestore: true)
        let session = store.workspaces[0].sessions[0]
        #expect(session.pendingRestoreCommand == "claude --resume abc")
        #expect(session.pendingSplitRestoreCommand == nil)
        #expect(session.splitRestoreCommand == nil)
        #expect(store.snapshot().workspaces[0].sessions[0].splitRestoreCommand == nil)
    }

    @Test func nonBootstrapRebuildDropsCapturedForegroundCommands() {
        // the window-close capture persists a live foreground argv; a mid-process reopen (window.select /
        // Open Window) or a Recent Closed reopen rebuilds through here and must NOT carry it into the surface
        // factory — that would re-execute the command with no quit/relaunch, against the documented
        // clean-quit-only replay.
        let store = makeStore()
        let snap = SessionSnapshot(id: UUID(), customName: nil, cwd: "/a", isSplit: true,
                                   foregroundCommand: ["tee", "/tmp/m"], splitForegroundCommand: ["tail", "-f"])
        let session = store.session(from: snap)
        #expect(session.foregroundCommand == nil)
        #expect(session.splitForegroundCommand == nil)
        #expect(session.pendingForegroundCommand == nil)
        #expect(session.pendingSplitForegroundCommand == nil)
    }
}
