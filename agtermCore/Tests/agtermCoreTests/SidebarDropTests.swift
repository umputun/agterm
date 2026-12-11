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

    private static let ids = (0..<8).map { _ in UUID() }

    private static let (a, h, b, c, k) = (ids[0], ids[1], ids[2], ids[3], ids[4])
}
