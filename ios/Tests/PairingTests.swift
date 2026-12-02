import agtermCore
import Foundation
import LocalAuthentication
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct PairingTests {
    let keys = FakeKeys()
    let store = HostStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("pairing-\(UUID().uuidString).json"))

    private func code(_ server: TestSSHServer, fingerprints: [String]? = nil) -> PairingCode {
        PairingCode(host: "127.0.0.1", port: server.port, user: "me",
                    fingerprints: fingerprints ?? [HostKeyFingerprint.sha256(server.hostKey.publicKey)])
    }

    private func pairing(_ code: PairingCode) -> Pairing {
        Pairing(code: code, store: store, keys: keys, timing: LinkTiming(sleep: ManualSleep().sleep))
    }

    @Test(arguments: [Host.Kind.mac, .server])
    func aPairedHostIsPinnedToThePresentedKeyAndKnowsItsKind(kind: Host.Kind) async throws {
        let versions = CatalogVersions(server: "1", protocolVersion: 1, catalog: 1, live: kind == .mac ? true : nil)
        var result = ControlResult()
        if kind == .mac { result.macCatalog = versions } else { result.versions = versions }
        let version = String(decoding: try JSONEncoder().encode(ControlResponse(ok: true, result: result)), as: UTF8.self)
        let server = try TestSSHServer(accept: [keys.publicKey]) { $0.contains("version") ? .exit(stdout: version, status: 0) : .silent }
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        let host = try #require(store.hosts.first)
        #expect(store.hosts.count == 1)
        #expect(host.hostKey == String(openSSHPublicKey: server.hostKey.publicKey))
        #expect(host.kind == kind)
        #expect(host.name == "127.0.0.1")
        #expect(pairing.state == .paired(Host(id: host.id, name: host.name, address: "127.0.0.1", port: server.port, user: "me",
                                              hostKey: host.hostKey, kind: kind, lastSeen: host.lastSeen)))
    }

    @Test func aHostWhoseKeyTheCodeDoesNotListIsNeverSaved() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let pairing = pairing(code(server, fingerprints: ["SHA256:mrqxmemH9fagdeT6pVMzakhZcCKSLodUU48BBpgiDFo"]))

        pairing.start()

        let presented = HostKeyFingerprint.sha256(server.hostKey.publicKey)
        #expect(await eventually { pairing.state == .hostKeyNotInCode(presented: presented) })
        #expect(store.hosts.isEmpty)
        #expect(server.seen.authRequests == 0)
    }

    @Test func aRefusedKeyWaitsForRetry() async throws {
        let server = try TestSSHServer(accept: [])
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()
        #expect(await eventually { pairing.state == .keyRefused })
        #expect(server.seen.connections == 1)
        server.accept([keys.publicKey])
        pairing.start()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        #expect(server.seen.connections == 2)
    }

    @Test func aCodeForAHostAlreadyAddedIsRefusedWithoutDialing() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        try store.add(Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me", hostKey: "ssh-ed25519 AAAA"))
        let pairing = pairing(code(server))

        pairing.start()

        #expect(pairing.state == .duplicate(name: "studio"))
        #expect(store.hosts.map(\.hostKey) == ["ssh-ed25519 AAAA"])
        #expect(server.seen.connections == 0)
    }

    @Test func aGrantTheSecureEnclaveRefusesAsksForFaceIDAgainAndDropsTheCachedOne() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        keys.refusal = LAError(.authenticationFailed)
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { pairing.state == .presenceNeeded })
        #expect(keys.forgotten == 1)
        #expect(store.hosts.isEmpty)
    }

    @Test func aHostThatAcceptsAfterCancelSavesNothing() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        server.holdAuth()
        let pairing = pairing(code(server))

        pairing.start()
        #expect(await eventually { server.seen.authRequests == 1 })
        pairing.cancel()
        server.releaseAuth()

        #expect(await eventually { server.seen.openConnections == 0 })
        #expect(store.hosts.isEmpty)
        #expect(pairing.state == .connecting)
    }
}
