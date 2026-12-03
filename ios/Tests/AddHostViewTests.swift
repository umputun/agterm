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

    @Test func aCodeWithoutAnInviteKeyOrOtherTextIsRefused() {
        let old = PairingCode(host: "studio.local", user: "me", fingerprints: [Self.fingerprint])
        #expect(AddHostView.code(from: old.url) == .failure(.noInvite))
        #expect(AddHostView.code(from: "https://example.com") == .failure(.notACode))
    }
}
