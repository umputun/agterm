import Testing
@testable import agtermCore

struct RemotesTests {
    private static let mac = RemoteSelf.Identity(names: ["umbp", "UMBP", "UMBP.local"], addresses: ["192.168.1.36", "fd00::36"],
                                                 ports: [22])

    @Test(arguments: [
        ("an address of this Mac", RemoteSelf.Target(host: "192.168.1.36", port: 22, addresses: ["192.168.1.36"]), true),
        ("an alias resolving to this Mac", RemoteSelf.Target(host: "studio.lan", port: 22, addresses: ["fd00::36"]), true),
        ("its LocalHostName", RemoteSelf.Target(host: "umbp.local", port: 22), true),
        ("loopback on the sshd port", RemoteSelf.Target(host: "127.0.0.1", port: 22, addresses: ["127.0.0.1"]), true),
        ("the container gate ssh://agterm@127.0.0.1:2222", RemoteSelf.Target(host: "127.0.0.1", port: 2222, addresses: ["127.0.0.1"]), false),
        ("another Mac", RemoteSelf.Target(host: "192.168.1.33", port: 22, addresses: ["192.168.1.33"]), false),
    ])
    func selfIsThisMacsOwnSshd(_ name: String, _ target: RemoteSelf.Target, _ expected: Bool) {
        #expect(RemoteSelf.isSelf(target, identity: Self.mac) == expected, "\(name)")
    }
}
