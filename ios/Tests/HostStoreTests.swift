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

    @Test func addedHostsSurviveAReload() throws {
        let store = HostStore(url: url)
        try store.add(host())
        try store.add(host(port: 2222))

        #expect(HostStore(url: url).hosts == store.hosts)
        #expect(store.hosts.count == 2)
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

    @Test func anotherUserOrPortIsAnotherHost() throws {
        let store = HostStore(url: url)
        try store.add(host())

        #expect(store.existing(PairingCode(host: "studio.local", port: 22, user: "other", fingerprints: [])) == nil)
        #expect(store.existing(PairingCode(host: "studio.local", port: 2222, user: "me", fingerprints: [])) == nil)
    }

    @Test func removeAndUpdate() throws {
        let store = HostStore(url: url)
        let first = host()
        let second = host(port: 2222)
        try store.add(first)
        try store.add(second)

        try store.update(first.id) { $0.kind = .mac }
        try store.remove(second.id)
        try store.update(second.id) { $0.kind = .server }

        #expect(HostStore(url: url).hosts.map(\.kind) == [.mac])
    }

    @Test(arguments: [("studio.local", "studio"), ("mac.tail1234.ts.net", "mac"), ("10.0.0.5", "10.0.0.5"), ("fe80::1", "fe80::1")])
    func aNewHostIsNamedForTheFirstLabelOfItsName(address: String, name: String) {
        #expect(Host.name(for: PairingCode(host: address, user: "me", fingerprints: [])) == name)
    }
}
