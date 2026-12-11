import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreFollowCompanionsTests {
    let store = makeStore()

    private func attachedRow(origin: String = "o1") throws -> Session {
        try addAttachedRow(to: store, workspace: store.workspaces.first?.id ?? store.addWorkspace(name: "work").id, origin: origin)
    }

    private func list(_ members: [(UUID, PresentationCompanions.Member.Kind)]) -> PresentationCompanions {
        PresentationCompanions(members: members.map { PresentationCompanions.Member(id: $0.0, kind: $0.1) })
    }

    @Test func aBaselinedRowAttachesNewMembersInOriginOrderAndMarksOnlyTheOnesShownHere() throws {
        let row = try attachedRow()
        let known = UUID()
        let page = UUID()
        let shell = UUID()
        let shown = UUID()
        store.baselineCompanions([known.uuidString], forSession: row.id)

        let follow = store.companionsToFollow(list([(page, .page), (known, .terminal), (shown, .terminal), (shell, .terminal)]),
                                              forSession: row.id, shown: [shown.uuidString.lowercased()])

        #expect(follow.attach == list([(page, .page), (shell, .terminal)]).members)
        #expect(follow.markOnly == [shown.uuidString])
    }
}
