import agtermCore
import Foundation
import Testing
@testable import agterm

struct SessionListTests {
    typealias Make = CatalogFixture

    // the host sends the top-level group last, which once listed it under every workspace
    @Test func topLevelSessionsComeBeforeTheWorkspaces() {
        let root = CatalogWorkspace(id: UUID(), name: "", root: true, sessions: [Make.session("top", status: .blocked)])
        let list = SessionList.build(Make.snapshot([
            Make.workspace("a", [Make.session("in a", status: .blocked)]), Make.workspace("b", [Make.session("in b", status: .blocked)]), root
        ]))
        #expect(list.workspaces.flatMap(\.rows).map(\.name) == ["top", "in a", "in b"])
        #expect(list.needsYou.map(\.name) == ["top", "in a", "in b"])
    }

    @Test func flaggedListsAFlaggedCompanionWithoutItsParent() {
        let parent = Make.session("parent")
        var companion = Make.session("companion", parent: parent.id)
        companion.fields.flagged = true
        let list = SessionList.build(Make.snapshot([Make.workspace("a", [parent, companion])]))
            .narrowed(by: SessionList.Narrowing(cutoff: nil, flagged: true, query: ""))
        #expect(list.workspaces.flatMap(\.rows).map { "\($0.name) \($0.depth)" } == ["companion 0"])
    }
}
