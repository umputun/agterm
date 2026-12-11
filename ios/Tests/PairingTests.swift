import agtermCore
import CryptoKit
import Foundation
import LocalAuthentication
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct PairingTests {
    let keys = FakeKeys()
    let invite = Curve25519.Signing.PrivateKey()
    let store = HostStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("pairing-\(UUID().uuidString).json"))

    private var invitePublicKey: NIOSSHPublicKey { NIOSSHPrivateKey(ed25519Key: invite).publicKey }

    private func code(_ server: TestSSHServer, fingerprints: [String]? = nil) -> PairingCode {
        PairingCode(host: "127.0.0.1", port: server.port, user: "me",
                    fingerprints: fingerprints ?? [HostKeyFingerprint.sha256(server.hostKey.publicKey)], inviteSeed: invite.rawRepresentation)
    }

    private func pairing(_ code: PairingCode, sleep: ManualSleep = ManualSleep()) -> Pairing {
        Pairing(code: code, store: store, keys: keys, deviceName: "Pocket", timing: LinkTiming(sleep: sleep.sleep))
    }

    private var paired: (Pairing) -> Bool { { if case .paired = $0.state { true } else { false } } }

    @Test(arguments: [Host.Kind.mac, .server])
    func theInviteInstallsTheIPhonesKeyWhichThenPairsThePinnedHost(kind: Host.Kind) async throws {
        let versions = CatalogVersions(server: "1", protocolVersion: 1, catalog: 1, live: kind == .mac ? true : nil)
        var result = ControlResult()
        if kind == .mac { result.macCatalog = versions } else { result.versions = versions }
        let version = String(decoding: try JSONEncoder().encode(ControlResponse(ok: true, result: result)), as: UTF8.self)
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey]) {
            TestSSHServer.Reply.redeemed($0) ?? ($0.contains("version") ? .exit(stdout: version, status: 0) : .silent)
        }
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        let host = try #require(store.hosts.first)
        #expect(store.hosts.count == 1)
        #expect(host.hostKey == String(openSSHPublicKey: server.hostKey.publicKey))
        #expect(host.kind == kind)
        #expect(server.seen.authenticated == [String(openSSHPublicKey: invitePublicKey), String(openSSHPublicKey: keys.publicKey)])
        let request = try #require(try JSONSerialization.jsonObject(with: server.seen.stdin) as? [String: String])
        #expect(request == ["key": keys.publicKeyLine, "name": "Pocket"])
        #expect(pairing.state == .paired(Host(id: host.id, name: host.name, address: "127.0.0.1", port: server.port, user: "me",
                                              hostKey: host.hostKey, kind: kind, lastSeen: host.lastSeen)))
    }

    @Test func aHostWhoseKeyTheCodeDoesNotListIsNeverSaved() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let pairing = pairing(code(server, fingerprints: ["SHA256:mrqxmemH9fagdeT6pVMzakhZcCKSLodUU48BBpgiDFo"]))

        pairing.start()

        let presented = HostKeyFingerprint.sha256(server.hostKey.publicKey)
        #expect(await eventually { pairing.state == .hostKeyNotInCode(presented: presented) })
        #expect(store.hosts.isEmpty)
        #expect(server.seen.authRequests == 0)
    }

    @Test func retryAfterTheCodeIsSpentKeepsTheHostKeyTheFirstLoginVerified() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let other = try TestSSHServer(accept: [keys.publicKey])
        defer { other.stop() }
        let fingerprints = [HostKeyFingerprint.sha256(server.hostKey.publicKey), HostKeyFingerprint.sha256(other.hostKey.publicKey)]
        let pairing = pairing(code(server, fingerprints: fingerprints))
        pairing.start()
        #expect(await eventually { pairing.state == .keyRefused })

        server.stop()
        let swapped = try TestSSHServer(port: server.port, hostKey: other.hostKey, accept: [keys.publicKey])
        defer { swapped.stop() }
        pairing.start()

        let presented = HostKeyFingerprint.sha256(other.hostKey.publicKey)
        #expect(await eventually { pairing.state == .hostKeyChanged(presented: presented) })
        #expect(store.hosts.isEmpty)
    }

    @Test func aHostThatAcceptsAfterCancelSavesNothing() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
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
