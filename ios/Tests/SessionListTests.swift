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
}
