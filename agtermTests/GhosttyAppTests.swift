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

    // a key the bundled libghostty no longer knows reads as the default, silently re-enabling bars
    func testProgressStyleFalseIsReadFromTheBundledConfig() throws {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString).conf")
        try "progress-style = false\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let cfg = try XCTUnwrap(ghostty_config_new())
        defer { ghostty_config_free(cfg) }
        file.path.withCString { ghostty_config_load_file(cfg, $0) }
        ghostty_config_finalize(cfg)

        XCTAssertFalse(GhosttyApp.readProgressStyle(cfg))
    }
}
