import Foundation
import Testing
@testable import agtermCore

struct HudTests {
    // 1e12 seconds is finite and positive and still traps the scheduler's nanosecond conversion, so finite
    // and nonnegative is not the same question as schedulable.
    @Test(arguments: [-0.5, Double.nan, Double.infinity, -Double.infinity, 1e12, HudSpec.maxHideAfter + 0.5])
    func unschedulableDurationsAreRejected(_ seconds: Double) {
        #expect(!HudSpec.isValidHideAfter(seconds))
    }

    #if canImport(Darwin)
    #endif

    #if canImport(Darwin)
    #endif

    #if canImport(Darwin)
    #endif

    #if canImport(Darwin)
    #endif

    #if canImport(Darwin)
    #endif

    #if canImport(Darwin)
    #endif

    @Test func omittedMarkdownAndFontSizeDecodeToPlainAndInherited() throws {
        let spec = try JSONDecoder().decode(HudSpec.self, from: Data(#"{"message":"working"}"#.utf8))

        #expect(spec.markdown == false)
        #expect(spec.fontSize == nil)
    }

    @Test func omittedStickyAndFrameDecodeToAFramedPanelWithItsMargin() throws {
        let spec = try JSONDecoder().decode(HudSpec.self, from: Data(#"{"message":"working"}"#.utf8))

        #expect(!spec.sticky)
        #expect(spec.frame)
    }
}
