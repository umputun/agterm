import Foundation
import Testing
@testable import agtermCore

struct CatalogDiffTests {
    @Test(arguments: CatalogFixture.transitions())
    func applyingTheChangesInOrderLandsOnTheNextCatalog(_ name: String, _ old: [CatalogWorkspace], _ new: [CatalogWorkspace]) {
        let current = CatalogFixture.snapshot(old)
        let next = CatalogFixture.snapshot(new)
        var applied = current

        for change in current.changes(to: next) { applied.apply(change) }

        #expect(applied.workspaces == next.workspaces, "\(name)")
    }
}
