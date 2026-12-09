import Foundation
import Testing
@testable import agtermCore

struct MacActivityTests {
    @Test(arguments: [
        (MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: 3600), nil, true),
        (MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: nil), 2, true),
        (MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: 119), 2, true),
        (MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: 120), 2, false),
        (MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: 299), 5, true),
        (MacActivity(displayAsleep: true, screenLocked: false, idleSeconds: 0), nil, false),
        (MacActivity(displayAsleep: false, screenLocked: true, idleSeconds: 0), nil, false),
        (MacActivity(displayAsleep: true, screenLocked: true, idleSeconds: 0), 30, false),
    ] as [(MacActivity, Int?, Bool)])
    func inUseFollowsDisplayLockAndTheTimer(activity: MacActivity, idleMinutes: Int?, inUse: Bool) {
        #expect(activity.inUse(idleMinutes: idleMinutes) == inUse)
    }
}
