#if !os(iOS)
import Foundation
import Testing
@testable import agtermCore

@Suite struct HostIdentityTests {
    static let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El"
    static let p256 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
    static let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN3E0V3cyG8bXmMEn8VhBoQPkGg8LLbsCxH7mLpg8Z4h"

    let keys: URL
    let calls = Locked([[String]]())

    init() throws {
        keys = FileManager.default.temporaryDirectory.appendingPathComponent("hostkeys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try Data("\(Self.ed25519) root@host\n".utf8).write(to: keys.appendingPathComponent("ssh_host_ed25519_key.pub"))
        try Data("\(Self.p256) root@host\n".utf8).write(to: keys.appendingPathComponent("ssh_host_ecdsa_key.pub"))
        try Data("ssh-rsa AAAAB3NzaC1yc2EAAAADAQAB root@host\n".utf8).write(to: keys.appendingPathComponent("ssh_host_rsa_key.pub"))
    }

    private func identity(sshd: [String: HostIdentity.Output] = [:], scanned: [String] = [], tailscale: String? = nil) -> HostIdentity {
        let calls = calls
        return HostIdentity(user: "me", home: "/Users/me", keyDirectory: keys.path) { argv in
            calls.withLock { $0.append(argv) }
            switch argv[0] {
            case "sshd": return sshd[argv.dropFirst().first(where: { $0 == "-T" }) ?? "-G"]
            case "ssh-keyscan": return HostIdentity.Output(status: 0, stdout: Data(scanned.map { "host \($0)\n" }.joined().utf8))
            case "ssh-keygen":
                let name = URL(fileURLWithPath: argv.last ?? "").lastPathComponent
                return HostIdentity.Output(status: 0, stdout: Data("256 SHA256:\(name) root@host (X)\n".utf8))
            case "tailscale": return tailscale.map { HostIdentity.Output(status: 0, stdout: Data($0.utf8)) }
            default: return nil
            }
        }
    }

    private static func config(_ text: String) -> HostIdentity.Output { .init(status: 0, stdout: Data(text.utf8)) }

    @Test func configPrefersTheMatchAwareQueryAndPassesOnlyTheKnownConnectionFacts() throws {
        let host = identity(sshd: ["-T": Self.config("port 2222\nauthorizedkeysfile .ssh/phones\n"), "-G": Self.config("port 22\n")])
        let config = try #require(host.config(address: "100.64.1.2", port: 2222))
        #expect(config.ports == [2222])
        #expect(config.authorizedKeysFiles == [".ssh/phones"])
        #expect(calls.withLock { $0 } == [["sshd", "-G"], ["sshd", "-G", "-T", "-C", "user=me,lport=2222,laddr=100.64.1.2"]])
    }

    @Test func configAsksAboutSshdsOwnPortAndLeavesANameOutOfTheLocalAddress() {
        let host = identity(sshd: ["-T": Self.config("port 2200\n"), "-G": Self.config("port 2200\nport 22\n")])
        _ = host.config(address: "mac.ts.net")
        #expect(calls.withLock { $0.last } == ["sshd", "-G", "-T", "-C", "user=me,lport=2200"])
    }

    @Test func configFallsBackToGlobalSettingsAndThenToNothing() {
        let fallback = identity(sshd: ["-T": .init(status: 255, stdout: Data()), "-G": Self.config("port 22\nport 2200\n")])
        #expect(fallback.config()?.ports == [22, 2200])
        #expect(identity().config() == nil)
        #expect(identity(sshd: ["-G": Self.config("hostkey /etc/ssh/k\n")]).config() == nil)
    }

    @Test(arguments: [
        (".ssh/authorized_keys .ssh/authorized_keys2", false),
        ("%h/.ssh/authorized_keys", false),
        ("/Users/%u/.ssh/authorized_keys", false),
        ("/etc/ssh/keys/%u", true),
        ("none", true),
        (".ssh/phones", true),
    ])
    func aKeysFileSshdDoesNotReadIsRefused(files: String, refused: Bool) throws {
        let config = try #require(HostIdentity.parseConfig(Data("port 22\nauthorizedkeysfile \(files)\n".utf8)))
        let refusal = identity().keysFileRefusal(URL(fileURLWithPath: "/Users/me/.ssh/authorized_keys"), config: config)
        #expect((refusal != nil) == refused)
        #expect(identity().keysFileRefusal(URL(fileURLWithPath: "/x"), config: nil) == nil)
    }

    @Test(arguments: [("forcecommand none\n", nil), ("forcecommand /usr/libexec/sftp-server -l INFO\n", "/usr/libexec/sftp-server -l INFO"), ("", nil)])
    func forceCommandIsReadUnlessNone(_ line: String, _ expected: String?) throws {
        let config = try #require(HostIdentity.parseConfig(Data("port 22\n\(line)".utf8)))
        #expect(config.forceCommand == expected)
    }

    @Test(arguments: [("permittunnel no\n", false), ("permittunnel point-to-point\n", true), ("permittunnel yes\n", true), ("", true)])
    func permitTunnelIsOnUnlessNo(_ line: String, _ expected: Bool) throws {
        let config = try #require(HostIdentity.parseConfig(Data("port 22\n\(line)".utf8)))
        #expect(config.permitTunnel == expected)
    }

    @Test func aCodeNamesOnlyTheHostKeysTheListenerPresented() {
        let pairing = identity(scanned: [Self.ed25519, Self.other]).pairing(address: "100.64.1.2", port: 2222, config: nil)
        #expect(pairing == .code(PairingCode(host: "100.64.1.2", port: 2222, user: "me", fingerprints: ["SHA256:ssh_host_ed25519_key.pub"])))
        #expect(calls.withLock { $0.contains(["ssh-keyscan", "-T", "3", "-p", "2222", "100.64.1.2"]) })
    }

    @Test func everyPresentedHostKeyIsAccepted() {
        let pairing = identity(scanned: [Self.p256, Self.ed25519]).pairing(address: "mac.local", port: 22, config: nil)
        #expect(pairing == .code(PairingCode(host: "mac.local", user: "me",
                                             fingerprints: ["SHA256:ssh_host_ecdsa_key.pub", "SHA256:ssh_host_ed25519_key.pub"])))
    }

    @Test func noListenerAndAForeignListenerGiveTheFingerprintsToCheckByHand() {
        let all = ["SHA256:ssh_host_ecdsa_key.pub", "SHA256:ssh_host_ed25519_key.pub"]
        #expect(identity().pairing(address: "mac.local", port: 22, config: nil)
            == .unconfirmed(.noListener(address: "mac.local", port: 22), fingerprints: all))
        #expect(identity(scanned: [Self.other]).pairing(address: "mac.local", port: 2222, config: nil)
            == .unconfirmed(.noUsableKey(address: "mac.local", port: 2222), fingerprints: all))
    }

    @Test func aListenerPresentingOnlyAnRSAKeyIsNotMistakenForNoListener() {
        let pairing = identity(scanned: ["ssh-rsa AAAAB3NzaC1yc2EAAAADAQAB"]).pairing(address: "mac.local", port: 22, config: nil)
        #expect(pairing == .unconfirmed(.noUsableKey(address: "mac.local", port: 22),
                                        fingerprints: ["SHA256:ssh_host_ecdsa_key.pub", "SHA256:ssh_host_ed25519_key.pub"]))
    }

    @Test func aListenerAnswersWithAKeyOfAnyTypeWhetherOrNotHostKeyFilesExist() throws {
        try FileManager.default.removeItem(at: keys)
        #expect(identity(scanned: ["ssh-rsa AAAAB3NzaC1yc2EAAAADAQAB"]).answers(address: "127.0.0.1", port: 22))
        #expect(!identity().answers(address: "127.0.0.1", port: 22))
        #expect(!identity(scanned: [Self.ed25519]).answers(address: "-oProxyCommand=x", port: 22))
    }

    @Test(arguments: ["-oProxyCommand=touch /tmp/x", "a,b", "10.0.0.0/8", "mac local"])
    func anAddressThatIsNotOneHostIsNeverScanned(address: String) {
        _ = identity(scanned: [Self.ed25519]).pairing(address: address, port: 22, config: nil)
        #expect(!calls.withLock { $0.contains { $0.first == "ssh-keyscan" } })
    }

    @Test func configuredHostKeysReplaceTheDirectoryAndMissingOnesGiveNoCode() {
        let configured = HostIdentity.Config(ports: [22], hostKeys: [keys.appendingPathComponent("ssh_host_ed25519_key").path],
                                             authorizedKeysFiles: [])
        #expect(identity(scanned: [Self.p256]).pairing(address: "h", port: 22, config: configured)
            == .unconfirmed(.noUsableKey(address: "h", port: 22), fingerprints: ["SHA256:ssh_host_ed25519_key.pub"]))
        let missing = HostIdentity.Config(ports: [22], hostKeys: ["/nonexistent/key"], authorizedKeysFiles: [])
        #expect(identity(scanned: [Self.p256]).pairing(address: "h", port: 22, config: missing) == .unconfirmed(.noKeyFiles, fingerprints: []))
    }

    @Test func theTailscaleNameComesFirst() {
        let host = identity(tailscale: #"{"Self":{"DNSName":"mac.tail1234.ts.net."}}"#)
        #expect(host.addresses().first == "mac.tail1234.ts.net")
        #expect(identity().addresses().first == HostIdentity.hostName())
        #expect(!identity().addresses().contains { $0 == "127.0.0.1" || $0 == "::1" || $0.hasPrefix("fe80") || $0.hasPrefix("169.254.") })
    }

    @Test func aFixtureConfigIsReadByEverySshdQueryAndOffersLoopbackWithoutListenAddresses() {
        let calls = calls
        let host = HostIdentity(user: "me", home: "/tmp/f", keyDirectory: "/tmp/f", sshdConfig: "/tmp/f/sshd_config", listenedOnly: true) { argv in
            calls.withLock { $0.append(argv) }
            return argv[0] == "sshd" ? Self.config("port 2422\n") : nil
        }
        #expect(host.config()?.ports == [2422])
        #expect(calls.withLock { $0 } == [["sshd", "-f", "/tmp/f/sshd_config", "-G"],
                                          ["sshd", "-f", "/tmp/f/sshd_config", "-G", "-T", "-C", "user=me,lport=2422"]])
        #expect(host.addresses() == ["127.0.0.1"])
    }

    @Test func aFixtureConfigOffersTheAddressesItsSshdListensOn() {
        let host = HostIdentity(user: "me", home: "/tmp/f", keyDirectory: "/tmp/f", sshdConfig: "/tmp/f/sshd_config", listenedOnly: true) { argv in
            argv[0] == "sshd" ? Self.config("port 2422\nlistenaddress 127.0.0.1:2422\nlistenaddress 192.168.1.33:2422\n"
                + "listenaddress [fd00::5]:2422\nlistenaddress 192.168.1.33:2423\nlistenaddress 0.0.0.0:2422\nlistenaddress [::]:2422\n") : nil
        }
        #expect(host.config()?.listenAddresses == ["127.0.0.1", "192.168.1.33", "fd00::5", "192.168.1.33", "0.0.0.0", "::"])
        #expect(host.addresses() == ["127.0.0.1", "192.168.1.33", "fd00::5"])
    }

    @Test func aFixtureListeningOnlyOnWildcardsOffersLoopback() {
        let host = HostIdentity(user: "me", home: "/tmp/f", keyDirectory: "/tmp/f", sshdConfig: "/tmp/f/sshd_config", listenedOnly: true) { argv in
            argv[0] == "sshd" ? Self.config("port 2422\nlistenaddress 0.0.0.0:2422\nlistenaddress [::]:2422\n") : nil
        }
        #expect(host.addresses() == ["127.0.0.1"])
    }

    @Test func aServingSshdAnswersEveryQueryFromItsProgramAndConfig() {
        let calls = Locked([[String]]())
        let custom = HostIdentity(user: "me", home: "/Users/me") { argv in
            calls.withLock { $0.append(argv) }
            return argv[0] == "/opt/homebrew/sbin/sshd" ? Self.config("port 2222\n") : nil
        }.serving(sshd: "/opt/homebrew/sbin/sshd", config: "/opt/homebrew/etc/ssh/sshd_config")
        #expect(custom.config()?.ports == [2222])
        #expect(calls.withLock { $0 } == [["/opt/homebrew/sbin/sshd", "-f", "/opt/homebrew/etc/ssh/sshd_config", "-G"],
                                          ["/opt/homebrew/sbin/sshd", "-f", "/opt/homebrew/etc/ssh/sshd_config", "-G", "-T", "-C",
                                           "user=me,lport=2222"]])
        #expect(custom.serving(sshd: "/opt/homebrew/sbin/sshd", config: nil).sshdConfig == nil)
    }

    @Test func aServingSshdListeningOnWildcardsOffersThisHostsAddresses() {
        let custom = HostIdentity(user: "me", home: "/Users/me") { argv in
            argv[0] == "/opt/homebrew/sbin/sshd" ? Self.config("port 2222\nlistenaddress 0.0.0.0:2222\nlistenaddress [::]:2222\n") : nil
        }.serving(sshd: "/opt/homebrew/sbin/sshd", config: "/opt/homebrew/etc/ssh/sshd_config")
        #expect(custom.config()?.listenAddresses == ["0.0.0.0", "::"])
        #expect(custom.addresses().first == HostIdentity.hostName())
        #expect(!custom.addresses().contains("127.0.0.1"))
    }
}
#endif
