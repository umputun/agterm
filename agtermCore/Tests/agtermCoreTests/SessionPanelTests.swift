import Foundation
import Testing
@testable import agtermCore

@MainActor
struct SessionPanelTests {
    let store = AppStore(persistence: makeStore().persistence, paneFinalizer: nil, daemonProbe: { _ in .running(42) })

    private func twoPanes(of store: AppStore) throws -> (owner: Session, shown: Session, workspace: UUID) {
        let workspace = store.addWorkspace(name: "work").id
        let owner = try #require(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let shown = try #require(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        shown.createSplitTerminal(id: UUID())
        shown.hasSplit = true
        shown.isSplit = true
        return (owner, shown, workspace)
    }

    private func leading(_ pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        _ = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):leader:1").map { ZmxLeadBook.shared.apply($0, pane: pane) }
    }

    @Test func aLateExitOfAReplacedSurfaceKeepsThePanelAndAnEndedPaneLeavesTheOther() throws {
        let (owner, shown, _) = try twoPanes(of: store)
        let panel = try #require(store.panel(showing: shown.id))
        #expect(store.openSessionPanel(owner.id, panel: panel, sizePercent: 95))
        let replaced = SpySurface(), first = SpySurface(), second = SpySurface()
        owner[panelPane: panel.panes[0].id] = replaced
        owner[panelPane: panel.panes[1].id] = second
        owner[panelPane: panel.panes[0].id] = first

        store.panelPaneEnded(replaced, in: owner.id)
        #expect(owner.sessionPanel?.panes == panel.panes)

        store.panelPaneEnded(first, in: owner.id)
        #expect(owner.sessionPanel?.panes == [panel.panes[1]])
        #expect(owner.focusedOverlaySurface === second)
        #expect(second.teardownCount == 0)

        store.panelPaneEnded(second, in: owner.id)
        #expect(owner.sessionPanel == nil)
        #expect(!owner.overlayActive)
    }

    @Test func eachPaneNamesTheRowWhoseHostRunsIt() throws {
        let (_, shown, workspace) = try twoPanes(of: store)
        let row = try addAttachedRow(to: store, workspace: workspace, split: true)
        row.isSplit = true
        let split = try #require(row.splitPaneIdentity)
        #expect(store.panel(showing: row.id) == nil)
        leading(row.paneIdentity)
        #expect(store.panel(showing: row.id) == nil)
        leading(split)

        #expect(store.panel(showing: shown.id)?.panes.map(\.source.remoteRow) == [nil, nil])
        #expect(store.panel(showing: row.id)?.panes.map(\.source.remoteRow) == [row.id, row.id])
        #expect(store.panel(showing: row.id)?.panes.map(\.sourcePane) == [row.paneIdentity, split])
    }

    @Test func aPanelClosesWhenTheAttachedRowItShowsGoesAwayInAnotherWindow() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = WindowLibrary(directory: directory, paneFinalizer: nil)
        let here = try #require(library.windows.first.flatMap { library.store(for: $0.id) })
        let other = try #require(library.store(for: library.newWindow(name: "other").id))
        let owner = try #require(here.workspaces.first?.sessions.first)
        let row = try addAttachedRow(to: other, workspace: #require(other.workspaces.first).id)
        leading(row.paneIdentity)
        #expect(here.openSessionPanel(owner.id, panel: try #require(other.panel(showing: row.id)), sizePercent: 95))
        let surface = SpySurface()
        owner.overlaySurface = surface

        other.closeSession(row.id)

        #expect(owner.sessionPanel == nil)
        #expect(!owner.overlayActive)
        #expect(surface.teardownCount == 1)
    }
}
