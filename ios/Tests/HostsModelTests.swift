import agtermCore
import Foundation
import Security
import Testing
@testable import agterm

@MainActor
struct HostsModelTests {
    let service = "com.umputun.agterm.ios.tests.\(UUID().uuidString)"
    let store = HostStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("hosts-\(UUID().uuidString).json"))

    private func model() -> HostsModel {
        HostsModel(store: store, loadKey: { [service] in try DeviceKey.loadOrCreate(service: service) })
    }

    private func removeKey() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    private func code(_ server: TestSSHServer) -> PairingCode {
        PairingCode(host: "127.0.0.1", port: server.port, user: "me", fingerprints: [HostKeyFingerprint.sha256(server.hostKey.publicKey)])
    }

    @Test func aPairedHostGetsItsRowOnceThePairingConnectionClosesAndThenDialsItsOwn() async throws {
        defer { removeKey() }
        let model = model()
        model.scene(.active)
        let server = try TestSSHServer(accept: [try model.deviceKey().publicKey]) { $0.contains("version") ? .silent : .exit(stdout: "", status: 0) }
        defer { server.stop() }
        let pairing = try model.pairing(code(server))

        pairing.start()
        #expect(await eventually { server.seen.commands.count == 1 })
        #expect(store.hosts.count == 1)
        #expect(model.links.isEmpty)
        pairing.cancel()

        let link = try #require(await eventually { model.links.count == 1 } ? model.links[store.hosts[0].id] : nil)
        #expect(await eventually { link.state == .connected })
        #expect(server.seen.connections == 2)
        #expect(server.seen.mostOpenAtOnce == 1)
        link.suspend()
    }

    @Test func backgroundingBeforeTheHostAnswersSavesNothingAndComingBackPairs() async throws {
        defer { removeKey() }
        let model = model()
        model.scene(.active)
        let server = try TestSSHServer(accept: [try model.deviceKey().publicKey])
        defer { server.stop() }
        server.holdAuth()
        let pairing = try model.pairing(code(server))

        pairing.start()
        #expect(await eventually { server.seen.authRequests == 1 })
        model.scene(.background)
        server.releaseAuth()
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.hosts.isEmpty)
        model.scene(.active)

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        let link = try #require(await eventually { model.links.count == 1 } ? model.links[store.hosts[0].id] : nil)
        #expect(await eventually { link.state == .connected })
        #expect(server.seen.connections == 3)
        model.scene(.background)
    }

    @Test func backgroundingDuringTheKindProbeShowsTheHostPairedWithItsKindUnknown() async throws {
        defer { removeKey() }
        let model = model()
        model.scene(.active)
        let server = try TestSSHServer(accept: [try model.deviceKey().publicKey]) { _ in .silent }
        defer { server.stop() }
        let pairing = try model.pairing(code(server))

        pairing.start()
        #expect(await eventually { server.seen.commands.count == 1 })
        model.scene(.background)

        let host = try #require(store.hosts.first)
        #expect(pairing.state == .paired(host))
        #expect(host.kind == nil)
        #expect(await eventually { model.links.count == 1 })
    }
}
