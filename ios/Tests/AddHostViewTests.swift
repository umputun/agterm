import agtermCore
import Testing
@testable import agterm

@MainActor
struct AddHostViewTests {
    nonisolated static let fingerprint = "SHA256:mrqxmemH9fagdeT6pVMzakhZcCKSLodUU48BBpgiDFo"

    @Test func typedFieldsMakeTheSameCodeAScanWould() {
        let code = ManualCodeView.code(address: " studio.local ", port: "2222", user: "me", fingerprint: Self.fingerprint + "\n")
        #expect(code == PairingCode(host: "studio.local", port: 2222, user: "me", fingerprints: [Self.fingerprint]))
    }

    @Test(arguments: [
        ("-oProxyCommand=x", "22", "me", fingerprint),
        ("studio.local", "0", "me", fingerprint),
        ("studio.local", "twenty", "me", fingerprint),
        ("studio.local", "22", "", fingerprint),
        ("studio.local", "22", "me", "SHA256:short"),
        ("studio.local", "22", "me", ""),
    ])
    func fieldsAScanWouldRefuseMakeNoCode(address: String, port: String, user: String, fingerprint: String) {
        #expect(ManualCodeView.code(address: address, port: port, user: user, fingerprint: fingerprint) == nil)
    }
}
