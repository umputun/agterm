import Foundation
import Testing
@testable import agtermCore

struct BuiltinActionTests {
    @Test func shippedDefaultsAreAllDistinct() {
        // resolveBuiltinOverrides' termination argument depends on this: every collision must involve at
        // least one user override, so no two shipped defaults may claim the same chord.
        let defaults = BuiltinAction.allCases.compactMap(\.defaultChord)
        #expect(Set(defaults).count == defaults.count)
    }
}
