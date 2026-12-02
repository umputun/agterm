import Foundation
import Testing
@testable import agterm

@MainActor
struct HostsViewTests {
    @Test func anUnreachableHostSaysWhenItWasLastSeen() {
        let now = Date(timeIntervalSince1970: 1_000_000)

        #expect(HostRow.unreachable(lastSeen: nil, now: now) == "not reachable")
        #expect(HostRow.unreachable(lastSeen: now.addingTimeInterval(-7200), now: now).hasPrefix("not reachable · last seen "))
    }

    @Test(arguments: [(LinkError.hostKeyChanged(presented: "x"), "the host's identity changed · tap for details"),
                      (.keyRefused, "the host refused this iPhone's key · tap to retry"),
                      (.presenceNeeded, "locked · tap to unlock")])
    func aStoppedHostSaysWhatATapDoes(reason: LinkError, text: String) {
        #expect(HostRow.stopped(reason) == text)
    }
}
