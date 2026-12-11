import GhosttyKit
import XCTest
@testable import agterm

@MainActor
final class GhosttyAppTests: XCTestCase {
    // pins #611: libghostty adopts the user's numeric locale and CoreSVG then mis-sizes SF Symbols.
    func testNumericLocaleIsPinnedAfterGhosttyInit() {
        XCTAssertNotNil(GhosttyApp.shared.app)

        XCTAssertEqual(setlocale(LC_NUMERIC, nil).map { String(cString: $0) }, "C")
    }
}
