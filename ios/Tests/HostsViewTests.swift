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

    @Test(arguments: [(HostSessions.Summary(windows: 3, worst: .blocked, partial: false), "3 windows"),
                      (.init(windows: 1, worst: nil, partial: false), "1 window"),
                      (.init(windows: 7, worst: .completed, partial: true), "7 windows · not all watched"),
                      (.init(windows: nil, worst: .active, partial: false), nil),
                      (.init(windows: nil, worst: nil, partial: true), "not all watched")] as [(HostSessions.Summary, String?)])
    func aSummarySaysWhenItCannotSeeEveryCatalog(summary: HostSessions.Summary, text: String?) {
        #expect(HostSummary.text(summary) == text)
    }
}
