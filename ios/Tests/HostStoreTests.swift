import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct HostStoreTests {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hosts-\(UUID().uuidString)/hosts.json")

    private func host(_ address: String = "studio.local", port: Int = 22, user: String = "me") -> Host {
        Host(name: "studio", address: address, port: port, user: user, hostKey: "ssh-ed25519 AAAA")
    }

    @Test func hostsSavedByAnOlderBuildStayPaired() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"""
        [{"id":"0C4E3B61-9E0A-4B1B-8E0C-5B8E1B7D2F10","name":"studio","address":"studio.local","port":22,"user":"me",
          "hostKey":"ssh-ed25519 AAAA"}]
        """#.utf8).write(to: url)

        #expect(HostStore(url: url).hosts.map(\.hostKey) == ["ssh-ed25519 AAAA"])
    }

    @Test(arguments: [("STUDIO.local", 22, "me"), ("studio.local", 22, "me")])
    func aSecondHostAtTheSameEndpointIsRefusedAndTheFirstKeepsItsKey(address: String, port: Int, user: String) throws {
        let store = HostStore(url: url)
        try store.add(host())

        #expect(throws: HostStore.Duplicate(name: "studio")) {
            try store.add(Host(name: "x", address: address, port: port, user: user, hostKey: "ssh-ed25519 BBBB"))
        }
        #expect(store.hosts.map(\.hostKey) == ["ssh-ed25519 AAAA"])
        #expect(store.existing(PairingCode(host: address, port: port, user: user, fingerprints: [])) == store.hosts.first)
    }
}
