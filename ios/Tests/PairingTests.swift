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

    private func confirmCode(_ server: TestSSHServer) -> PairingCode {
        var code = code(server)
        code.confirm = true
        return code
    }

    private func confirmServer(accept: [NIOSSHPublicKey]) throws -> TestSSHServer {
        try TestSSHServer(accept: accept) {
            $0.contains("phone redeem") ? .streamWith(#"{"confirm":"482913","expires":1}"# + "\n") : .exit(stdout: "", status: 127)
        }
    }

    private var paired: (Pairing) -> Bool { { if case .paired = $0.state { true } else { false } } }

    @Test func aConfirmCodeShowsTheHostsDigitsAndPairsOnceTheHostAddsTheKey() async throws {
        let server = try confirmServer(accept: [invitePublicKey, keys.publicKey])
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()
        #expect(await eventually { pairing.state == .confirming(digits: "482913") })
        #expect(server.seen.authenticated == [String(openSSHPublicKey: invitePublicKey)])
        server.emit(#"{"added":true}"# + "\n")
        server.exitStreams(status: 0)

        #expect(await eventually { paired(pairing) })
    }

    @Test func aDeclinedRequestIsFinalAndNeverTriesTheIPhonesKey() async throws {
        let server = try confirmServer(accept: [invitePublicKey, keys.publicKey])
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()
        #expect(await eventually { pairing.state == .confirming(digits: "482913") })
        server.emit(#"{"added":false,"confirmed":false}"# + "\n")
        server.exitStreams(status: 1)

        #expect(await eventually { pairing.state == .notConfirmed })
        #expect(server.seen.authenticated == [String(openSSHPublicKey: invitePublicKey)])
        #expect(store.hosts.isEmpty)
    }

    @Test func aLostReplyAfterTheHostAddedTheKeyStillPairs() async throws {
        let server = try confirmServer(accept: [invitePublicKey, keys.publicKey])
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()
        #expect(await eventually { pairing.state == .confirming(digits: "482913") })
        server.endStreams()

        #expect(await eventually { paired(pairing) })
    }

    @Test func aLostReplyTheHostNeverConfirmedNeedsANewCode() async throws {
        let server = try confirmServer(accept: [invitePublicKey])
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()
        #expect(await eventually { pairing.state == .confirming(digits: "482913") })
        server.endStreams()

        #expect(await eventually { pairing.state == .notConfirmed })
    }

    @Test func aConnectionLostBeforeTheDigitsIsNotARefusedCode() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) { $0.contains("phone redeem") ? .stream : .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()
        #expect(await eventually { server.streamsOpened == 1 })
        server.endStreams()

        #expect(await eventually { pairing.state == .notConfirmed })
    }

    @Test func theDigitsGoAwayOnceTheRequestEndsWhileTheIPhonesKeyIsTried() async throws {
        let server = try confirmServer(accept: [invitePublicKey, keys.publicKey])
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()
        #expect(await eventually { pairing.state == .confirming(digits: "482913") })
        server.holdAuth()
        server.endStreams()
        #expect(await eventually { pairing.state == .connecting })
        server.releaseAuth()

        #expect(await eventually { paired(pairing) })
    }

    @Test func aHostThatSendsNoDigitsInTheCommandDeadlineEndsTheWait() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) { $0.contains("phone redeem") ? .stream : .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let sleep = ManualSleep()
        let pairing = pairing(confirmCode(server), sleep: sleep)
        let timing = LinkTiming()

        pairing.start()
        #expect(await eventually { pairing.state == .waitingForHost && sleep.pending.contains(timing.run) })
        #expect(sleep.pending.contains(timing.confirm))
        sleep.fire(timing.run)

        #expect(await eventually { pairing.state == .notConfirmed })
    }

    @Test func aRedeemTheHostRefusesShowsNoDigits() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) {
            $0.contains("phone redeem") ? .exitAfterInput(stdout: "", status: 1) : .silent
        }
        defer { server.stop() }
        let pairing = pairing(confirmCode(server))

        pairing.start()

        #expect(await eventually { pairing.state == .codeRefused })
    }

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

    @Test func aCodeTheHostRefusesSaysSoAndSavesNothing() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) {
            $0.contains("phone redeem") ? .exitAfterInput(stdout: "", status: 1) : .silent
        }
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { pairing.state == .codeRefused })
        #expect(store.hosts.isEmpty)
    }

    @Test func aLostRedeemAnswerStillTriesTheIPhonesKey() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey]) { $0.contains("phone redeem") ? .refuseExec : .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        #expect(store.hosts.count == 1)
    }

    @Test func aRefusedIPhoneKeyAfterARedeemWaitsForRetry() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()
        #expect(await eventually { pairing.state == .keyRefused })
        server.accept([invitePublicKey, keys.publicKey])
        pairing.start()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
    }

    @Test func aSpentCodeStillPairsWhenTheHostTakesTheIPhonesKey() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { $0.contains("version") ? .exit(stdout: "", status: 127) : .silent }
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        #expect(store.hosts.map(\.hostKey) == [String(openSSHPublicKey: server.hostKey.publicKey)])
        #expect(server.seen.stdin.isEmpty)
    }

    @Test func aHostWithNothingListeningSaysTheConnectionWasRefused() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey])
        let code = code(server)
        server.stop()
        let pairing = pairing(code)

        pairing.start()

        #expect(await eventually { pairing.state == .unreachable(.refused) })
        #expect(store.hosts.isEmpty)
    }

    @Test func aHostThatTakesNeitherKeyRefusesTheCode() async throws {
        let server = try TestSSHServer(accept: [])
        defer { server.stop() }
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { pairing.state == .codeRefused })
        #expect(store.hosts.isEmpty)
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

    // sshd at MaxAuthTries 1 drops the connection where it would refuse the spent code
    @Test func retryTriesTheIPhonesKeyWhenTheHostDropsTheSpentCodesLogin() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
        defer { server.stop() }
        let pairing = pairing(code(server))
        pairing.start()
        #expect(await eventually { pairing.state == .keyRefused })
        let asked = server.seen.authRequests
        server.accept([invitePublicKey, keys.publicKey])
        server.holdAuth()

        pairing.start()
        #expect(await eventually { server.seen.authRequests > asked })
        server.dropConnections()
        server.releaseAuth()

        #expect(await eventually { if case .paired = pairing.state { true } else { false } })
        #expect(server.seen.authenticated.last == String(openSSHPublicKey: keys.publicKey))
    }

    @Test func aDeclinedFaceIDSendsNoRedeem() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
        defer { server.stop() }
        keys.declines = true
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { pairing.state == .presenceNeeded })
        #expect(server.seen.connections == 0)
    }

    @Test func aCodeForAHostAlreadyAddedIsRefusedWithoutDialing() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey])
        defer { server.stop() }
        try store.add(Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me", hostKey: "ssh-ed25519 AAAA"))
        let pairing = pairing(code(server))

        pairing.start()

        #expect(pairing.state == .duplicate(name: "studio"))
        #expect(store.hosts.map(\.hostKey) == ["ssh-ed25519 AAAA"])
        #expect(server.seen.connections == 0)
    }

    @Test func aGrantTheSecureEnclaveRefusesAsksForFaceIDAgainAndDropsTheCachedOne() async throws {
        let server = try TestSSHServer(accept: [invitePublicKey, keys.publicKey]) { TestSSHServer.Reply.redeemed($0) ?? .exit(stdout: "", status: 127) }
        defer { server.stop() }
        keys.refusal = LAError(.authenticationFailed)
        let pairing = pairing(code(server))

        pairing.start()

        #expect(await eventually { pairing.state == .presenceNeeded })
        #expect(keys.forgotten == 1)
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
