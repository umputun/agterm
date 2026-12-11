import Foundation
import Testing
@testable import agtermCore

struct ControlResolveTests {
    private let a = UUID(uuidString: "9F3CAAAA-0000-0000-0000-000000000001")!
    private let b = UUID(uuidString: "9FABBBBB-0000-0000-0000-000000000002")!
    private let c = UUID(uuidString: "1234CCCC-0000-0000-0000-000000000003")!

    @Test func ambiguousPrefixListsHits() {
        // "9f" matches both a and b
        let result = ControlResolve.resolve("9f", candidates: [a, b, c], active: nil)
        #expect(result == .ambiguous([a, b]))
    }

    @Test func emptyTargetIsNotFound() {
        // an empty prefix would otherwise match every candidate — guard it to .notFound.
        #expect(ControlResolve.resolve("", candidates: [a, b, c], active: a) == .notFound)
        #expect(ControlResolve.resolve("", candidates: [a], active: nil) == .notFound)
    }
}
