import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct AddHostViewTests {
    nonisolated static let fingerprint = "SHA256:mrqxmemH9fagdeT6pVMzakhZcCKSLodUU48BBpgiDFo"

    @Test func aCodeWithItsInviteKeyStartsPairing() {
        let code = PairingCode(host: "studio.local", port: 2222, user: "me", fingerprints: [Self.fingerprint],
                               inviteSeed: Data(repeating: 7, count: 32))
        #expect(AddHostView.code(from: " \(code.url)\n") == .success(code))
    }

    @Test func aDialFailureSaysWhatToCheckInPlainWords() {
        #expect(PairingProgressView.message(.unreachable, host: "192.168.1.33", port: 22).contains("allow Local Network access for Agterm"))
        #expect(PairingProgressView.message(.refused, host: "192.168.1.33", port: 2422)
            == "192.168.1.33 refused the connection on port 2422. Check that ssh is listening there.")
        #expect(PairingProgressView.message(.timedOut, host: "studio.local", port: 22) == "Connecting to studio.local timed out.")
    }

    @Test func aCodeWithoutAnInviteKeyOrOtherTextIsRefused() {
        let old = PairingCode(host: "studio.local", user: "me", fingerprints: [Self.fingerprint])
        #expect(AddHostView.code(from: old.url) == .failure(.noInvite))
        #expect(AddHostView.code(from: "https://example.com") == .failure(.notACode))
    }
}
