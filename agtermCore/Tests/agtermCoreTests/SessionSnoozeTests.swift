import Foundation
import Testing
@testable import agtermCore

struct SessionSnoozeTests {
    // a far wire `until` trapped converting its minutes to Int
    @Test func aReturnTimeFarAwayFormatsWithoutTrapping() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = SnoozeReturnTime(Date(timeIntervalSince1970: 1e300), now: now, locale: Locale(identifier: "en_US"))
        #expect(!text.isDuration)
    }
}
