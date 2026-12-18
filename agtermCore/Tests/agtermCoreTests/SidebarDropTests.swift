import Foundation
import Testing
@testable import agtermCore

struct SidebarDropTests {
    // MARK: - Workspace reorder against a FILTERED tree

    @Test func filteredWorkspaceDropBeforeTheFirstVisibleRowKeepsTheHiddenWorkspaceAhead() {
        // A B C D with {B, D} marked: drag D above B. The mapped index 1 leaves hidden A first; the raw
        // slot 0 would have jumped D ahead of A too — a reorder the user never saw and could not aim at.
        let insert = SidebarDrop.workspaceInsertIndex(visibleIndices: [1, 3], slot: 0)
        let move = SidebarDrop.resolveWorkspace(sourceIndex: 3, count: 4, childIndex: insert)
        #expect(move == SidebarDrop.WorkspaceResolution(dropChildIndex: 1, destination: 1))
    }

    @Test func severalDraggedSessionsLandWhereTheGapWasDrawn() {
        let (here, there) = (UUID(), UUID())
        func drop(_ indices: [Int], from source: UUID, at slot: Int) -> Int? {
            SidebarDrop.resolveSessions(sources: indices.map { .init(workspace: source, index: $0) },
                                        target: .workspaceRow(id: here, sessionCount: 5), childIndex: slot)?.destination
        }
        #expect(drop([0, 2], from: here, at: 4) == 2)
        #expect(drop([0, 3], from: here, at: 1) == 0)
        #expect(drop([1, 2], from: here, at: 2) == nil)
        #expect(drop([0, 1], from: there, at: 4) == 4)
        #expect(drop([0, 1], from: here, at: SidebarDrop.onItemIndex) == 3)
    }

    @Test func aDropBelowTheLastRowLandsBelowItWhenASnoozedRowSitsAbove() {
        #expect(SidebarDrop.fullSlot(visiblePositions: [1, 2], slot: 2) == 3)
        #expect(SidebarDrop.fullSlot(visiblePositions: [1, 2], slot: 0) == 1)
    }

    @Test func aDropInTheFlaggedTreeLandsBesideTheRowItWasAimedAt() {
        let (here, there) = (UUID(), UUID())
        func drop(from source: UUID, _ index: Int, at slot: Int) -> Int? {
            let child = SidebarDrop.flaggedTreeChildIndex(visibleIndices: [1, 3], slot: slot)
            return SidebarDrop.resolveSessions(sources: [.init(workspace: source, index: index)],
                                               target: .workspaceRow(id: here, sessionCount: 5), childIndex: child)?.destination
        }
        #expect(drop(from: here, 3, at: 0) == 1)
        #expect(drop(from: here, 1, at: 2) == 3)
        #expect(drop(from: there, 0, at: 1) == 3)
        #expect(drop(from: there, 0, at: 2) == 4)
    }

    @Test func flaggedRowsAreReorderedOnlyWhenWhatIsShownChanges() {
        let (a, b, c) = (UUID(), UUID(), UUID())
        let moved = SidebarDrop.resolveFlaggedReorder(order: [a, b, c], dragged: [c, a], onRow: nil, childIndex: 1)
        #expect(moved?.ids == [a, c])
        #expect(moved?.anchor == b)
        #expect(moved?.placement == .before)

        let workspace = UUID()
        let tree = SidebarDrop.FlaggedTree(workspaces: [(id: workspace, sessions: [a, b, c])], flagged: [a, c])
        #expect(!tree.changesView(moving: [a], to: .init(workspace: workspace, dropChildIndex: 2, destination: 1)))
        #expect(tree.changesView(moving: [a], to: .init(workspace: workspace, dropChildIndex: 3, destination: 2)))
    }

    @Test func aDraggedCompanionJoinsTheGroupItWasDroppedOn() {
        let (parent, other) = (UUID(), UUID())
        func drop(_ row: SidebarDrop.CompanionDropRow, at index: Int) -> SidebarDrop.CompanionReparent? {
            SidebarDrop.companionReparent(from: parent, onto: row, childIndex: index)
        }
        #expect(drop(.parent(other), at: SidebarDrop.onItemIndex) == .init(parent: other, slot: 0))
        #expect(drop(.parent(other), at: 2) == .init(parent: other, slot: 2))
        #expect(drop(.companion(parent: other, position: 1), at: SidebarDrop.onItemIndex) == .init(parent: other, slot: 2))
        #expect(drop(.companion(parent: parent, position: 1), at: 0) == nil)
    }
}
