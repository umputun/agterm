import agtermCore
import Testing
@testable import agterm

struct LeadTrackerTests {
    private let attachment = ZmxLeadAttachment(nonce: "n1", claim: true)

    private func title(_ role: String, _ generation: Int, nonce: String = "n1") -> String {
        "zmx-role;\(nonce):\(role):\(generation)"
    }

    @Test func anOlderGenerationAForeignNonceAndOtherTitlesChangeNothing() {
        var tracker = LeadTracker(attachment: attachment)
        _ = tracker.apply(title: title("leader", 5))

        #expect(tracker.apply(title: title("follower", 4)) == .none)
        #expect(tracker.apply(title: title("follower", 9, nonce: "other")) == .none)
        #expect(tracker.apply(title: "vim README.md") == .none)
        #expect(tracker.apply(title: "zmx-role;n1:boss:6") == .none)
        #expect(tracker.role == .leader)
    }
}
