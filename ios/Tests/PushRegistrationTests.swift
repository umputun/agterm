import CryptoKit
import DeviceCheck
import Foundation
import NIOConcurrencyHelpers
import Security
import Testing
@testable import agterm

/// FakeRelay answers each relay path from its script, in order, and records what it was sent.
final class FakeRelay: Sendable {
    struct Sent: Equatable {
        let path: String
        let body: [String: String]
    }

    private let state = NIOLockedValueBox<(script: [String: [(Int, String)?]], sent: [Sent])>(([:], []))

    func script(_ path: String, _ replies: (Int, String)?...) {
        state.withLockedValue { $0.script[path, default: []] += replies }
    }

    var sent: [Sent] { state.withLockedValue { $0.sent } }

    func sent(_ path: String) -> [Sent] { sent.filter { $0.path == path } }

    var relay: PushRelay {
        PushRelay { [self] request in
            let path = request.url?.lastPathComponent ?? ""
            let body = request.httpBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            let reply = state.withLockedValue { value -> (Int, String)? in
                value.sent.append(Sent(path: path, body: body))
                guard var replies = value.script[path], !replies.isEmpty else {
                    return path == "challenge" ? (200, #"{"challenge":"1764849600.c.s"}"#) : nil
                }
                let next = replies.removeFirst()
                value.script[path] = replies
                return next
            }
            return reply.map { ($0.0, Data($0.1.utf8)) }
        }
    }
}

/// FakeAttest stands in for App Attest, failing calls from its script and recording each one.
@MainActor
final class FakeAttest: AppAttest {
    var isSupported = true
    var keys = 0
    var attests: [(key: String, hash: Data)] = []
    var assertions: [(key: String, hash: Data)] = []
    var attestFailures: [DCError.Code] = []
    var assertFailures: [DCError.Code] = []

    func generateKey() async throws -> String {
        keys += 1
        return "key\(keys)"
    }

    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data {
        attests.append((keyId, clientDataHash))
        if !attestFailures.isEmpty { throw DCError(attestFailures.removeFirst()) }
        return Data("attestation-\(keyId)".utf8)
    }

    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data {
        assertions.append((keyId, clientDataHash))
        if !assertFailures.isEmpty { throw DCError(assertFailures.removeFirst()) }
        return Data("assertion-\(keyId)".utf8)
    }
}

@MainActor
struct PushEnrollmentTests {
    let service = "com.umputun.agterm.ios.tests.push.\(UUID().uuidString)"
    let relay = FakeRelay()
    let attest = FakeAttest()
    let host = UUID()
    static let token = String(repeating: "ab", count: 32)
    static let registered = #"{"registration":"reg","expires":1767441600}"#

    private func enrollment() -> PushEnrollment {
        PushEnrollment(attest: attest, relay: relay.relay, keychain: Keychain(service: service, account: "attest"), sleep: { _ in })
    }

    private func removeItems() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    @Test func theRegisterTextMatchesTheRelaysSharedFixtureByteForByte() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../push-relay/test/fixtures/register-body.json")
        let fixture = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        let body = try JSONDecoder().decode([String: String].self, from: Data(try #require(fixture["body"]).utf8))
        let sent = try #require(body["clientData"])
        let fields = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])

        let text = PushRelay.clientData(challenge: try #require(fields["challenge"] as? String), token: try #require(fields["token"] as? String),
                                        host: try #require((fields["host"] as? String).flatMap(UUID.init(uuidString:))))

        #expect(text == body["clientData"])
        #expect(Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == fixture["clientDataSha256"])
    }

    @Test func aFirstRegistrationAttestsOnceAndSignsTheExactTextItSends() async throws {
        defer { removeItems() }
        relay.script("attest", (200, #"{"credential":"cred"}"#))
        relay.script("register", (200, Self.registered), (200, Self.registered))
        let enrollment = enrollment()

        let first = await enrollment.register(token: Self.token, host: host)
        _ = await enrollment.register(token: Self.token, host: UUID())

        #expect(first == PushEnrollment.Registration(registration: "reg", expires: Date(timeIntervalSince1970: 1_767_441_600)))
        #expect(attest.keys == 1 && relay.sent("attest").count == 1)
        let sent = try #require(relay.sent("register").first?.body)
        #expect(sent["credential"] == "cred")
        let clientData = try #require(sent["clientData"])
        #expect(attest.assertions.first?.hash == Data(SHA256.hash(data: Data(clientData.utf8))))
        #expect(attest.attests.first?.hash == Data(SHA256.hash(data: Data("1764849600.c.s".utf8))))
    }

    @Test func hostsRegisteringTogetherShareOneAttestation() async {
        defer { removeItems() }
        relay.script("attest", (200, #"{"credential":"cred"}"#))
        relay.script("register", (200, Self.registered), (200, Self.registered))
        let enrollment = enrollment()

        async let first = enrollment.register(token: Self.token, host: host)
        async let second = enrollment.register(token: Self.token, host: UUID())
        let results = await [first, second]

        #expect(results.allSatisfy { $0 != nil })
        #expect(attest.keys == 1 && relay.sent("attest").count == 1)
    }

    @Test func aLostOrFailingRelayAnswerIsRepeatedWithTheSameAttestation() async {
        defer { removeItems() }
        relay.script("attest", nil, (200, #"{"credential":"cred"}"#))
        relay.script("register", (503, "{}"), (429, "{}"), (200, Self.registered))

        #expect(await enrollment().register(token: Self.token, host: host) != nil)
        #expect(relay.sent("attest").count == 2 && relay.sent("attest")[0] == relay.sent("attest")[1])
        #expect(relay.sent("register").count == 3)
    }

    @Test func appleUnavailableIsRetriedWithTheSameKeyAndHash() async {
        defer { removeItems() }
        attest.attestFailures = [.serverUnavailable]
        relay.script("attest", (200, #"{"credential":"cred"}"#))
        relay.script("register", (200, Self.registered))

        #expect(await enrollment().register(token: Self.token, host: host) != nil)
        #expect(attest.keys == 1 && attest.attests.count == 2)
        #expect(attest.attests[0].key == attest.attests[1].key && attest.attests[0].hash == attest.attests[1].hash)
    }

    @Test func aKeyAppleOrTheRelayRefusesIsReplacedOnce() async {
        defer { removeItems() }
        attest.attestFailures = [.invalidKey]
        relay.script("attest", (403, #"{"error":"attestation refused"}"#), (200, #"{"credential":"cred"}"#))
        relay.script("register", (200, Self.registered))

        #expect(await enrollment().register(token: Self.token, host: host) == nil)
        #expect(attest.keys == 2)

        #expect(await enrollment().register(token: Self.token, host: host) != nil)
        #expect(attest.keys == 3)
    }

    @Test func aCredentialTheRelayNoLongerOpensIsReplacedAndTheRegistrationRetried() async throws {
        defer { removeItems() }
        relay.script("attest", (200, #"{"credential":"old"}"#), (200, #"{"credential":"new"}"#))
        relay.script("register", (403, #"{"error":"bad credential"}"#), (200, Self.registered))

        #expect(await enrollment().register(token: Self.token, host: host) != nil)
        #expect(relay.sent("register").map { $0.body["credential"] } == ["old", "new"])
        let saved = try #require(try Keychain(service: service, account: "attest").read())
        #expect(String(decoding: saved, as: UTF8.self).contains("new"))
    }

    @Test func aDeviceWithoutAppAttestHasNoPushAndCallsNothing() async {
        attest.isSupported = false

        #expect(await enrollment().register(token: Self.token, host: host) == nil)
        #expect(relay.sent.isEmpty && attest.keys == 0)
    }
}

@MainActor
final class FakeHosts {
    var hosts: [UUID] = []
    var online: Set<UUID> = []
    var registrations: [Date] = []
    var tokens: [String] = []
    var registerHold: CheckedContinuation<Void, Never>?
    var holdingRegister = false
    var filed: [(PushRegistrations.Wanted, UUID)] = []
    var hold: CheckedContinuation<Void, Never>?
    var holding = false
    var answers = true

    func effects() -> PushRegistrations.Effects {
        PushRegistrations.Effects(
            hosts: { [unowned self] in hosts },
            register: { [unowned self] token, _ in
                tokens.append(token)
                if holdingRegister { await withCheckedContinuation { registerHold = $0 } }
                let expires = Date().addingTimeInterval(PushRegistrations.life)
                registrations.append(expires)
                return PushEnrollment.Registration(registration: "reg\(registrations.count)", expires: expires)
            },
            connected: { [unowned self] in online.contains($0) },
            file: { [unowned self] wanted, host in
                filed.append((wanted, host))
                if holding { await withCheckedContinuation { hold = $0 } }
                return answers
            })
    }
}

@MainActor
struct PushRegistrationsTests {
    let keychain = Keychain(service: "com.umputun.agterm.ios.tests.push.\(UUID().uuidString)", account: "hosts")
    let fake = FakeHosts()
    let token = String(repeating: "cd", count: 32)

    private func registrations(now: @escaping () -> Date = Date.init) -> PushRegistrations {
        PushRegistrations(effects: fake.effects(), keychain: keychain, now: now)
    }

    @Test func nothingRegistersUntilAlertsAreAllowedAndATokenArrives() async {
        defer { keychain.delete() }
        fake.hosts = [UUID()]
        let pushes = registrations()

        pushes.received(token)
        pushes.refresh()
        #expect(fake.registrations.isEmpty)

        pushes.permitted(true)
        #expect(await eventually { pushes.entries.count == 1 })
    }

    @Test func anOfflineHostGetsItsRegistrationOnItsNextConnect() async {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries[host]?.version == 1 })
        #expect(fake.filed.isEmpty)

        fake.online = [host]
        pushes.connected(host)

        #expect(await eventually { pushes.entries[host]?.delivered == 1 })
        #expect(fake.filed.count == 1 && fake.registrations.count == 1)
    }

    @Test func aRefusalClearsOnlyHostsHoldingARegistrationAndAReturnRegistersThemAgain() async {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.online = [host]
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries[host]?.delivered == 1 })

        pushes.permitted(false)
        pushes.permitted(false)
        #expect(await eventually { pushes.entries[host]?.delivered == 2 })
        #expect(pushes.entries[host]?.wanted == .clear && pushes.entries[host]?.version == 2)

        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries[host]?.delivered == 3 && fake.registrations.count == 2 })
    }

    @Test func aChangeMadeWhileAnotherIsOnItsWayIsSentAfterIt() async throws {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.online = [host]
        fake.holding = true
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { fake.hold != nil })

        pushes.permitted(false)
        fake.holding = false
        fake.hold?.resume()

        #expect(await eventually { pushes.entries[host]?.delivered == 2 })
        #expect(fake.filed.map { $0.0 == .clear } == [false, true])
    }

    @Test func aWaitOnAHostEndsOnlyOnceTheFilingOnItsWayDoes() async throws {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.online = [host]
        fake.holding = true
        let pushes = registrations()
        await pushes.settled(host)
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { fake.hold != nil })
        let settled = Counter()

        Task { await pushes.settled(host); settled.count += 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(settled.count == 0)
        fake.holding = false
        fake.hold?.resume()

        #expect(await eventually { settled.count == 1 })
    }

    @Test func aRefiledHostIsSentItsRegistrationAgain() async {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.online = [host]
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries[host]?.delivered == 1 })

        pushes.refile(host)
        pushes.refile(UUID())

        #expect(await eventually { pushes.entries[host]?.delivered == 2 })
        #expect(fake.filed.count == 2 && fake.filed[0].0 == fake.filed[1].0)
        #expect(pushes.entries.count == 1)
    }

    @Test func aHostThatDoesNotConfirmKeepsItsChangePending() async {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.online = [host]
        fake.answers = false
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { fake.filed.count == 1 })

        fake.answers = true
        pushes.connected(host)

        #expect(await eventually { pushes.entries[host]?.delivered == 1 })
        #expect(fake.registrations.count == 1)
    }

    @Test func aRegistrationIsRenewedOnConnectOnceItIsADayOld() async {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.online = [host]
        var now = Date()
        let pushes = registrations { now }
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries[host]?.delivered == 1 })

        now = now.addingTimeInterval(PushRegistrations.renewAge - 60)
        pushes.connected(host)
        #expect(fake.registrations.count == 1)

        now = now.addingTimeInterval(120)
        pushes.connected(host)
        #expect(await eventually { pushes.entries[host]?.delivered == 2 && fake.registrations.count == 2 })
    }

    @Test func aNewTokenRegistersEveryHostAgainAndARemovedHostIsForgotten() async {
        defer { keychain.delete() }
        let (kept, removed) = (UUID(), UUID())
        fake.hosts = [kept, removed]
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries.count == 2 })

        fake.hosts = [kept]
        pushes.forget(removed)
        pushes.received(String(repeating: "ef", count: 32))

        #expect(await eventually { pushes.entries[kept]?.version == 2 })
        #expect(pushes.entries[removed] == nil && fake.registrations.count == 3)
    }

    @Test func aTokenThatChangesWhileAHostRegistersRegistersItForTheNewOne() async throws {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        fake.holdingRegister = true
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { fake.registerHold != nil })

        let newer = String(repeating: "ef", count: 32)
        pushes.received(newer)
        fake.holdingRegister = false
        fake.registerHold?.resume()

        #expect(await eventually { fake.tokens == [token, newer] && pushes.entries[host] != nil })
        let wanted = try #require(pushes.entries[host]?.wanted)
        #expect(wanted == .set(PushEnrollment.Registration(registration: "reg2", expires: try #require(fake.registrations.last)), token: newer))
    }

    @Test func theStateOutlivesTheAppForTheNextLaunch() async {
        defer { keychain.delete() }
        let host = UUID()
        fake.hosts = [host]
        let pushes = registrations()
        pushes.permitted(true)
        pushes.received(token)
        #expect(await eventually { pushes.entries[host]?.version == 1 })

        #expect(registrations().entries == pushes.entries)
    }
}
