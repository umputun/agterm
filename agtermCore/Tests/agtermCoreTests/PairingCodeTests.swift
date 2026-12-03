import Foundation
import Testing
@testable import agtermCore

@Suite struct PairingCodeTests {
    static let fp1 = "SHA256:v94tXtStsbw2dnShQc8XCBdfVUmaDNoJd/P2njZQCSM"
    static let fp2 = "SHA256:dTEKDfmJZpthrLChtXnKhYI+2SfZtOdsqHwooHJMoTk"

    @Test(arguments: [
        PairingCode(host: "mac.tail1234.ts.net", user: "umputun", fingerprints: [fp1]),
        PairingCode(host: "fd7a:115c:a1e0::1", port: 2222, user: "umputun", fingerprints: [fp1, fp2]),
        PairingCode(host: "192.168.1.20", port: 65535, user: "a.b-c_d", fingerprints: [fp2]),
        PairingCode(host: "mac.local", port: 2422, user: "me", fingerprints: [fp1, fp2], inviteSeed: Data(repeating: 0xfb, count: 32)),
        PairingCode(host: "srv", user: "me", fingerprints: [fp1], inviteSeed: Data(repeating: 1, count: 32), confirm: true),
    ])
    func aCodeReadsBackAsItself(code: PairingCode) {
        #expect(PairingCode(url: code.url) == code)
    }

    @Test func theDefaultPortIsLeftOutAndSeparatorsAreEscaped() {
        let code = PairingCode(host: "fd7a::1", user: "me", fingerprints: [Self.fp2])
        #expect(code.url == "agterm://host?h=fd7a%3A%3A1&u=me&fp=SHA256%3AdTEKDfmJZpthrLChtXnKhYI%2B2SfZtOdsqHwooHJMoTk")
        #expect(PairingCode(host: "h", port: 2222, user: "me", fingerprints: [Self.fp1]).url.contains("&p=2222&"))
    }

    @Test(arguments: [
        "https://host?h=a&u=b&fp=\(fp1)",
        "agterm://session?h=a&u=b&fp=\(fp1)",
        "agterm://host?u=b&fp=\(fp1)",
        "agterm://host?h=a&fp=\(fp1)",
        "agterm://host?h=a&u=b",
        "agterm://host?h=a&u=b&fp=MD5:aa",
        "agterm://host?h=a&u=b&fp=SHA256:",
        "agterm://host?h=a&p=0&u=b&fp=\(fp1)",
        "agterm://host?h=a&p=65536&u=b&fp=\(fp1)",
        "agterm://host?h=a&p=x&u=b&fp=\(fp1)",
        "agterm://host?h=a&h=evil&u=b&fp=\(fp1)",
        "agterm://host?h=a&u=b&fp=\(fp1)&fp=\(fp2)",
        "agterm://host?h=a&u=b&fp=SHA256:abc",
        "agterm://host?h=a&u=b&fp=\(fp1)%20trailing",
        "agterm://host?h=a&u=b&fp=\(fp1),",
        "agterm://host?h=-oProxyCommand%3Dx&u=b&fp=\(fp1)",
        "agterm://host?h=a%20b&u=b&fp=\(fp1)",
        "agterm://host?h=a&u=b&fp=\(fp1)&k=AAAA",
        "agterm://host?h=a&u=b&fp=\(fp1)&k=not-base64",
        "agterm://host?h=a&u=b%20c&fp=\(fp1)",
        "agterm://host?h=a&u=b&fp=\(fp1)&c=yes",
    ])
    func anIncompleteAmbiguousOrForeignCodeIsRefused(text: String) {
        #expect(PairingCode(url: text) == nil)
    }

    @Test(arguments: [("100.64.1.2", true), ("fd7a::1", true), ("mac.tail1234.ts.net", true), ("localhost", true),
                      ("-oProxyCommand=x", false), ("a,b", false), ("mac.", false), ("-mac", false), ("a b", false), ("", false)])
    func onlyOneIPOrDNSNameIsDialable(address: String, dialable: Bool) {
        #expect(PairingCode.isDialable(address) == dialable)
    }
}
