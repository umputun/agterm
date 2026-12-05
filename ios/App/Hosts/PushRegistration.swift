import CryptoKit
import DeviceCheck
import Foundation
import os

/// AppAttest is the App Attest service as enrollment uses it.
@MainActor
protocol AppAttest {
    var isSupported: Bool { get }
    func generateKey() async throws -> String
    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data
    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data
}

extension DCAppAttestService: AppAttest {}

/// PushRelay is agterm's push relay as the phone calls it.
struct PushRelay {
    /// Transport sends one request and returns its HTTP status and body, nil when no response came.
    typealias Transport = @Sendable (URLRequest) async -> (status: Int, body: Data)?

    static let base = URL(string: "https://push.agterm.com")!
    var transport: Transport = PushRelay.send

    /// Reply is the relay's answer: its status and the fields of its JSON object.
    struct Reply {
        let status: Int
        let fields: [String: Any]

        var error: String? { fields["error"] as? String }
        /// transient is an answer worth repeating the same request for.
        var transient: Bool { status == 429 || status >= 500 }
    }

    /// call sends a GET, or a POST of `body` as JSON; nil when no answer came.
    func call(_ path: String, _ body: [String: String]? = nil) async -> Reply? {
        var request = URLRequest(url: Self.base.appendingPathComponent(path), timeoutInterval: 15)
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(body)
        }
        guard let (status, data) = await transport(request) else { return nil }
        return Reply(status: status, fields: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    /// clientData is the text a registration's assertion signs. The relay hashes these exact bytes and then parses
    /// them, so it is built once and sent as a string, in the field order its fixture records.
    static func clientData(challenge: String, token: String, host: UUID) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        func quoted(_ text: String) -> String { String(decoding: (try? encoder.encode(text)) ?? Data(), as: UTF8.self) }
        return #"{"v":1,"op":"register","challenge":"# + quoted(challenge) + #","token":"# + quoted(token)
            + #","host":"# + quoted(host.uuidString.lowercased()) + "}"
    }

    @Sendable static func send(_ request: URLRequest) async -> (status: Int, body: Data)? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, data)
    }
}

/// PushEnrollment turns an APNs token into a relay registration for one host. The App Attest key is attested once per
/// install, and each registration is signed by it, so only a genuine agterm app gets one.
@MainActor
final class PushEnrollment {
    /// Registration is the relay's grant for one phone-host pair, opaque to the phone.
    struct Registration: Codable, Equatable {
        let registration: String
        let expires: Date
    }

    private struct Enrolled: Codable, Equatable {
        let keyId: String
        let credential: String
    }

    private enum Step<Value> {
        case done(Value)
        case again
        case stale
        case stop
    }

    static let backoff: [TimeInterval] = [1, 4]
    private static let logger = Logger(subsystem: "com.umputun.agterm.ios", category: "push")

    private let attest: AppAttest
    private let relay: PushRelay
    private let keychain: Keychain
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var enrolling: Task<Enrolled?, Never>?

    init(attest: AppAttest = DCAppAttestService.shared, relay: PushRelay = PushRelay(),
         keychain: Keychain = Keychain(service: "com.umputun.agterm.ios.push", account: "attest"),
         sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.attest = attest
        self.relay = relay
        self.keychain = keychain
        self.sleep = sleep
    }

    /// register asks the relay for `host`'s registration; nil on a device without App Attest or when the relay
    /// would not give one. A key the relay no longer takes is replaced once.
    func register(token: String, host: UUID) async -> Registration? {
        guard attest.isSupported else { return nil }
        for _ in 0..<2 {
            guard let enrolled = await credential() else { return nil }
            let step = await retrying { await self.registerOnce(token: token, host: host, enrolled) }
            switch step {
            case .done(let registration): return registration
            case .stale: forget(enrolled)
            default: return nil
            }
        }
        return nil
    }

    private func registerOnce(token: String, host: UUID, _ enrolled: Enrolled) async -> Step<Registration> {
        guard let reply = await relay.call("challenge") else { return .again }
        guard reply.status == 200, let challenge = reply.fields["challenge"] as? String else { return reply.transient ? .again : .stop }
        let clientData = PushRelay.clientData(challenge: challenge, token: token, host: host)
        let assertion: Data
        do {
            assertion = try await attest.generateAssertion(enrolled.keyId, clientDataHash: Self.hash(clientData))
        } catch {
            return Self.step(error)
        }
        let body = ["credential": enrolled.credential, "clientData": clientData, "assertion": assertion.base64EncodedString()]
        guard let answer = await relay.call("register", body) else { return .again }
        switch (answer.status, answer.error) {
        case (200, _):
            guard let registration = answer.fields["registration"] as? String,
                  let expires = answer.fields["expires"] as? Double else { return .stop }
            return .done(Registration(registration: registration, expires: Date(timeIntervalSince1970: expires)))
        case (403, "bad credential"), (403, "attestation refused"): return .stale
        case (403, "bad challenge"): return .again
        default:
            Self.logger.notice("register refused: \(answer.status, privacy: .public)")
            return answer.transient ? .again : .stop
        }
    }

    /// credential is the attested key, made once and shared by every host's registration asked for meanwhile.
    private func credential() async -> Enrolled? {
        if let data = try? keychain.read(), let saved = try? JSONDecoder().decode(Enrolled.self, from: data) { return saved }
        if let enrolling { return await enrolling.value }
        let task = Task { await self.enroll() }
        enrolling = task
        let enrolled = await task.value
        enrolling = nil
        return enrolled
    }

    /// enroll attests a new key. A key App Attest attests only once, so a refused attestation or a challenge that ran
    /// out takes a new key and a new challenge; a lost relay answer re-sends the same attestation.
    private func enroll() async -> Enrolled? {
        for _ in 0..<2 {
            let step = await enrollOnce()
            switch step {
            case .done(let enrolled):
                try? keychain.write(JSONEncoder().encode(enrolled))
                return enrolled
            case .stale: continue
            default: return nil
            }
        }
        return nil
    }

    private func enrollOnce() async -> Step<Enrolled> {
        let keyId: String
        do {
            keyId = try await attest.generateKey()
        } catch {
            return .stop
        }
        let issued: Step<String> = await retrying {
            guard let reply = await self.relay.call("challenge") else { return .again }
            guard reply.status == 200, let challenge = reply.fields["challenge"] as? String else { return reply.transient ? .again : .stop }
            return .done(challenge)
        }
        guard case .done(let challenge) = issued else { return .stop }
        let attested: Step<Data> = await retrying {
            do {
                return .done(try await self.attest.attestKey(keyId, clientDataHash: Self.hash(challenge)))
            } catch {
                return Self.step(error)
            }
        }
        let attestation: Data
        switch attested {
        case .done(let data): attestation = data
        case .stale: return .stale
        default: return .stop
        }
        let body = ["keyId": keyId, "attestation": attestation.base64EncodedString(), "challenge": challenge]
        return await retrying {
            guard let reply = await self.relay.call("attest", body) else { return .again }
            if reply.status == 200, let credential = reply.fields["credential"] as? String {
                return .done(Enrolled(keyId: keyId, credential: credential))
            }
            if reply.status == 403 { return .stale }
            Self.logger.notice("attest refused: \(reply.status, privacy: .public)")
            return reply.transient ? .again : .stop
        }
    }

    /// forget drops a credential the relay no longer takes, unless another registration already replaced it.
    private func forget(_ enrolled: Enrolled) {
        guard let data = try? keychain.read(), (try? JSONDecoder().decode(Enrolled.self, from: data)) == enrolled else { return }
        keychain.delete()
    }

    /// retrying repeats `work` after each backoff step while it asks to go again.
    private func retrying<Value>(_ work: () async -> Step<Value>) async -> Step<Value> {
        var delays = Self.backoff[...]
        while true {
            let step = await work()
            guard case .again = step else { return step }
            guard let delay = delays.popFirst() else { return .stop }
            await sleep(delay)
        }
    }

    /// step reads an App Attest failure: Apple being unavailable is retried, a key it refuses is replaced.
    private static func step<Value>(_ error: Error) -> Step<Value> {
        switch (error as? DCError)?.code {
        case .serverUnavailable: .again
        case .invalidKey: .stale
        default: .stop
        }
    }

    private static func hash(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }
}

/// PushRegistrations keeps what each host should hold for this phone's alerts, a registration or nothing, and files it
/// with the host over its link. A change is versioned, and the host's answer acknowledges only the version it was sent,
/// so a change made while one is on its way is sent after it. The state survives restarts, so a host offline at a
/// change gets it on its next connect.
@MainActor
final class PushRegistrations {
    /// Wanted is what a host should hold: a registration for this phone's current token, or nothing.
    enum Wanted: Codable, Equatable {
        case set(PushEnrollment.Registration, token: String)
        case clear
    }

    struct Entry: Codable, Equatable {
        var wanted: Wanted
        var version: Int
        var delivered: Int
    }

    /// Effects is what the registrations need from the app: the hosts, a relay registration, and a host's link.
    struct Effects {
        var hosts: @MainActor () -> [UUID]
        var register: @MainActor (_ token: String, _ host: UUID) async -> PushEnrollment.Registration?
        var connected: @MainActor (UUID) -> Bool
        var file: @MainActor (Wanted, _ host: UUID) async -> Bool
    }

    /// renewAge is how old a registration gets before a renewal; the relay grants `life`.
    static let renewAge: TimeInterval = 24 * 3600
    static let life: TimeInterval = 30 * 24 * 3600

    private(set) var entries: [UUID: Entry]
    private var token: String?
    private var allowed: Bool?
    private var registering: Set<UUID> = []
    private var sending: Set<UUID> = []
    private var waiting: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private let effects: Effects
    private let keychain: Keychain
    private let now: () -> Date

    init(effects: Effects, keychain: Keychain = Keychain(service: "com.umputun.agterm.ios.push", account: "hosts"),
         now: @escaping () -> Date = Date.init) {
        self.effects = effects
        self.keychain = keychain
        self.now = now
        entries = (try? keychain.read()).flatMap { try? JSONDecoder().decode([UUID: Entry].self, from: $0) } ?? [:]
    }

    /// received takes the APNs token iOS hands the app after each registration, the same one or a new one.
    func received(_ token: String) {
        self.token = token
        refresh()
    }

    /// permitted follows the user's choice in Settings: allowed registers every host, refused clears every host that
    /// holds a registration.
    func permitted(_ allowed: Bool) {
        self.allowed = allowed
        guard !allowed else { return refresh() }
        for (host, entry) in entries where entry.wanted != .clear { want(.clear, for: host) }
    }

    /// connected renews the host's registration when due and sends whatever it has not acknowledged yet.
    func connected(_ host: UUID) {
        refresh()
        Task { await send(host) }
    }

    /// forget drops a removed host's state; `HostsModel.remove` asks a connected host to drop its registration.
    func forget(_ host: UUID) {
        entries[host] = nil
        save()
    }

    /// refile sends the host's registration again, so the host's book holds this entry's after a twin entry for the
    /// same machine overwrote it.
    func refile(_ host: UUID) {
        guard let entry = entries[host] else { return }
        want(entry.wanted, for: host)
    }

    /// settled returns once no filing for `host` is on its way, so a filing made after it reaches the host last.
    func settled(_ host: UUID) async {
        guard sending.contains(host) else { return }
        await withCheckedContinuation { waiting[host, default: []].append($0) }
    }

    /// refresh registers every host that lacks a registration for the current token or holds one due for renewal.
    func refresh() {
        guard allowed == true, let token else { return }
        for host in effects.hosts() where due(host, token: token) && !registering.contains(host) {
            registering.insert(host)
            Task {
                let registration = await effects.register(token, host)
                registering.remove(host)
                guard allowed == true, effects.hosts().contains(host) else { return }
                guard self.token == token else { return refresh() }
                if let registration { want(.set(registration, token: token), for: host) }
            }
        }
    }

    private func due(_ host: UUID, token: String) -> Bool {
        guard case .set(let registration, let held)? = entries[host]?.wanted, held == token else { return true }
        return registration.expires.timeIntervalSince(now()) < Self.life - Self.renewAge
    }

    private func want(_ wanted: Wanted, for host: UUID) {
        let entry = entries[host]
        entries[host] = Entry(wanted: wanted, version: (entry?.version ?? 0) + 1, delivered: entry?.delivered ?? 0)
        save()
        Task { await send(host) }
    }

    /// send files the host's pending versions one at a time while its link is up; a failure waits for the next connect.
    private func send(_ host: UUID) async {
        guard !sending.contains(host) else { return }
        sending.insert(host)
        defer {
            sending.remove(host)
            waiting.removeValue(forKey: host)?.forEach { $0.resume() }
        }
        while let entry = entries[host], entry.version > entry.delivered, effects.connected(host) {
            guard await effects.file(entry.wanted, host), entries[host] != nil else { return }
            let delivered = max(entries[host]?.delivered ?? 0, entry.version)
            entries[host]?.delivered = delivered
            save()
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? keychain.write(data)
    }
}
