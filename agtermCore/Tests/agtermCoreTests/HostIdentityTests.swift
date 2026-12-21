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

    @Test func runBoundedDrainsAFullStderrAndStdoutWithoutStallingTheChild() throws {
        let output = try #require(HostIdentity.runBounded(["/bin/sh", "-c", "head -c 70000 /dev/zero >&2; head -c 70000 /dev/zero"]))
        #expect(output.status == 0)
        #expect(output.stderr.count == 70000 && output.stdout.count == 70000)
    }

    #if os(macOS)
    @Test(arguments: [false, true])
    func theBundledTailscaleOffersItsDNSNameFirstFromAGUIProcess(brokenLauncher: Bool) throws {
        defer { try? FileManager.default.removeItem(at: keys) }
        let cli = keys.appendingPathComponent("Tailscale")
        try Data(#"""
        #!/bin/sh
        if [ "$TAILSCALE_BE_CLI" = 1 ]; then
            printf '%s\n' '{"Self":{"DNSName":"mac.example.ts.net."}}'
        else
            printf '%s\n' 'The Tailscale GUI failed to start'
        fi
        """#.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let bundledRuns = Locked(0)
        let host = HostIdentity(user: "me", home: "/Users/me") { argv in
            if argv[0] == "tailscale", brokenLauncher { return .init(status: 1, stdout: Data()) }
            guard argv[0] == "/Applications/Tailscale.app/Contents/MacOS/Tailscale" else { return nil }
            guard bundledRuns.withLock({ $0 += 1; return $0 == 1 }) else { return nil }
            return HostIdentity.runBounded([cli.path] + argv.dropFirst())
        }
        #expect(Array(host.addresses().prefix(2)) == ["mac.example.ts.net", HostIdentity.hostName()])
    }
    #endif

    @Test func aCodeNamesOnlyTheHostKeysTheListenerPresented() {
        let pairing = identity(scanned: [Self.ed25519, Self.other]).pairing(address: "100.64.1.2", port: 2222, config: nil)
        #expect(pairing == .code(PairingCode(host: "100.64.1.2", port: 2222, user: "me", fingerprints: ["SHA256:ssh_host_ed25519_key.pub"])))
        #expect(calls.withLock { $0.contains(["ssh-keyscan", "-T", "3", "-p", "2222", "100.64.1.2"]) })
    }

    // macos writes sshd's host keys only on the first connection after Remote Login is turned on
    @Test func keysTheFirstScanCreatesStillMakeACode() throws {
        let empty = keys.appendingPathComponent("fresh")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let pub = empty.appendingPathComponent("ssh_host_ed25519_key.pub")
        let remoteLoginOn = Locked(false)
        let identity = HostIdentity(user: "me", home: "/Users/me", keyDirectory: empty.path) { argv in
            switch argv[0] {
            case "ssh-keyscan":
                guard remoteLoginOn.withLock({ $0 }) else { return nil }
                try? Data("\(Self.ed25519) root@host\n".utf8).write(to: pub)
                return HostIdentity.Output(status: 0, stdout: Data("host \(Self.ed25519)\n".utf8))
            case "ssh-keygen": return HostIdentity.Output(status: 0, stdout: Data("256 SHA256:k root@host (ED25519)\n".utf8))
            default: return nil
            }
        }
        #expect(identity.pairing(address: "127.0.0.1", port: 22, config: nil)
            == .unconfirmed(.noListener(address: "127.0.0.1", port: 22), fingerprints: []))
        remoteLoginOn.withLock { $0 = true }
        #expect(identity.pairing(address: "127.0.0.1", port: 22, config: nil)
            == .code(PairingCode(host: "127.0.0.1", port: 22, user: "me", fingerprints: ["SHA256:k"])))
    }

    @Test(arguments: ["-oProxyCommand=touch /tmp/x", "a,b", "10.0.0.0/8", "mac local"])
    func anAddressThatIsNotOneHostIsNeverScanned(address: String) {
        _ = identity(scanned: [Self.ed25519]).pairing(address: address, port: 22, config: nil)
        #expect(!calls.withLock { $0.contains { $0.first == "ssh-keyscan" } })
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
}
#endif
