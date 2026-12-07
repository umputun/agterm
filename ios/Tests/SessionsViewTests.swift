import Foundation
import Testing
@testable import agterm

@MainActor
struct SessionsViewTests {
    @Test(arguments: [(LinkError.hostKeyChanged(presented: "x"), "studio's identity changed. Open it from the hosts list to see what changed.", false),
                      (.keyRefused, "studio refused this iPhone's key.", true),
                      (.presenceNeeded, "Locked. Unlock to see studio's sessions.", true),
                      (.closed("x"), "The connection to studio stopped.", true)])
    func aStoppedLinkSaysWhyAndOffersARetryOnlyWhereARedialHelps(reason: LinkError, text: String, retryable: Bool) {
        #expect(SessionsView.stopped(reason, host: "studio") == text)
        #expect(SessionsView.retryable(reason) == retryable)
    }
}
