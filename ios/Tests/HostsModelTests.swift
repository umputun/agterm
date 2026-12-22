import agtermCore
import Foundation
import CryptoKit
import NIOSSH
import Security
import Testing
@testable import agterm

@MainActor
struct HostsModelTests {
    let service = "com.umputun.agterm.ios.tests.\(UUID().uuidString)"
    let invite = Curve25519.Signing.PrivateKey()
    let store = HostStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("hosts-\(UUID().uuidString).json"))
    let asked = Counter()

    private func model(holdBackground: @escaping HostsModel.BackgroundHold = { work, finish in
        Task { @MainActor in
            await work()
            finish()
        }
    }) -> HostsModel {
        HostsModel(store: store, loadKey: { [service] in try DeviceKey.loadOrCreate(service: service) }, holdBackground: holdBackground,
                   notifications: .init(allowed: { nil }, ask: { [asked] in asked.count += 1; return false }, register: {}),
                   pushKeychain: Keychain(service: service, account: "push"))
    }

    @Test func theAppLaunchesIntoItsOnlyHostAndOnTheHostListOtherwise() {
        let hosts = ["studio", "server"].map { Host(name: $0, address: $0, port: 22, user: "me", hostKey: "x") }

        #expect(HostsView.start([]) == [])
        #expect(HostsView.start([hosts[0]]) == [.host(hosts[0].id)])
        #expect(HostsView.start(hosts) == [])
    }

    private func removeKey() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }

    private func code(_ server: TestSSHServer) -> PairingCode {
        PairingCode(host: "127.0.0.1", port: server.port, user: "me", fingerprints: [HostKeyFingerprint.sha256(server.hostKey.publicKey)],
                    inviteSeed: invite.rawRepresentation)
    }

    private func keys(_ model: HostsModel) throws -> [NIOSSHPublicKey] {
        [NIOSSHPrivateKey(ed25519Key: invite).publicKey, try model.deviceKey().publicKey]
    }

    @Test func removingAConnectedHostAsksItToStopAlertingThisPhone() async throws {
        defer { removeKey() }
        let model = model()
        model.scene(.active)
        let server = try TestSSHServer(accept: try keys(model)) {
            TestSSHServer.Reply.redeemed($0) ?? ($0.contains("version") ? .silent : .exit(stdout: #"{"push":false}"#, status: 0))
        }
        defer { server.stop() }
        let pairing = try model.pairing(code(server), name: "iPhone")
        pairing.start()
        #expect(await eventually { server.seen.commands.count == 2 })
        pairing.cancel()
        let link = try #require(await eventually { model.links.count == 1 } ? model.links[store.hosts[0].id] : nil)
        #expect(await eventually { link.state == .connected })

        try model.remove(store.hosts[0])

        #expect(model.links.isEmpty && store.hosts.isEmpty)
        #expect(await eventually { server.seen.commands.contains { $0.contains("push") && $0.contains("--clear") } })
        #expect(await eventually { link.state == .idle })
    }

    private func row(_ name: String) -> CatalogSession {
        let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        let pane = CatalogPane(identity: UUID(), daemon: ZmxSupport.daemonName(for: UUID()), endpoint: endpoint)
        return CatalogSession(fields: CatalogFixture.session(name).fields, panes: [pane])
    }

    private func shown(_ model: HostsModel, rows: [CatalogSession]? = nil) async throws -> (TestSSHServer, HostLink, PaneSession) {
        let version = #"{"ok":true,"result":{"versions":{"server":"1","protocol":1,"catalog":1}}}"#
        let server = try TestSSHServer(accept: [try model.deviceKey().publicKey]) { command in
            if command.contains("version") { return .exit(stdout: version, status: 0) }
            return command.contains("presence") ? .exit(stdout: #"{"ok":true}"#, status: 0) : .stream
        }
        try store.add(Host(name: "studio", address: "127.0.0.1", port: server.port, user: "me",
                           hostKey: String(openSSHPublicKey: server.hostKey.publicKey), kind: .server))
        model.sync()
        model.scene(.active)
        let id = store.hosts[0].id
        let sessions = try #require(model.sessions[id])
        let link = try #require(model.links[id])
        #expect(await eventually { sessions.catalogs.count == 1 && server.streamsOpened == 1 })
        let rows = rows ?? [row("a")]
        server.emit(CatalogFixture.text([CatalogFixture.hello(), .snapshot(CatalogFixture.snapshot([CatalogFixture.workspace("w", rows)]))]))
        #expect(await eventually { sessions.catalogs.first?.snapshot != nil })
        let shown = try #require(sessions.openPane(rows[0].id, window: nil))
        return (server, link, shown)
    }

    // a failed key read at launch left stored hosts hidden after unlock and dropped the alert that launched the app
    @Test func aKeyUnreadableAtLaunchIsReadAgainWhenTheAppComesToTheFront() throws {
        defer { removeKey() }
        try store.add(Host(name: "studio", address: "127.0.0.1", port: 1, user: "me",
                           hostKey: String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: .init()).publicKey)))
        var locked = true
        let model = HostsModel(store: store, loadKey: { [service] in
            if locked { throw KeychainError(status: errSecInteractionNotAllowed) }
            return try DeviceKey.loadOrCreate(service: service)
        }, notifications: .init(allowed: { false }, ask: { false }, register: {}), pushKeychain: Keychain(service: service, account: "push"))
        #expect(model.links.isEmpty)
        let alert = PushAlert(host: store.hosts[0].id, window: UUID(), session: UUID(), pane: UUID())
        model.open(alert)

        locked = false
        model.scene(.active)

        #expect(model.links[store.hosts[0].id] != nil)
        #expect(model.sessions[store.hosts[0].id]?.alert == alert)
        #expect(model.opening == alert.host)
        model.scene(.background)
    }

    @Test func backgroundingHandsTheShownPaneBackBeforeTheLinkGoes() async throws {
        defer { removeKey() }
        var held: [(() async -> Void, () -> Void)] = []
        let model = model { held.append(($0, $1)) }
        let (server, link, pane) = try await shown(model)
        defer { server.stop() }

        model.scene(.background)
        #expect(held.count == 1)
        #expect(link.state == .connected)

        await held[0].0()
        #expect(!pane.isLeaving)
        held[0].1()
        #expect(link.state == .idle)
    }

    @Test(arguments: [false, true])
    func backgroundingRightAfterAPaneLeftWaitsForTheHostToHearIt(switching: Bool) async throws {
        defer { removeKey() }
        var held: [(() async -> Void, () -> Void)] = []
        let model = model { held.append(($0, $1)) }
        let first = row("a"), second = row("b")
        let (server, _, pane) = try await shown(model, rows: [first, second])
        defer { server.stop() }
        let sessions = try #require(model.sessions[store.hosts[0].id])
        let left = try #require(first.panes.first?.identity.uuidString)
        #expect(await eventually { server.seen.commands.contains { $0.contains("presence") && $0.contains(left) } })
        server.holdOpens()

        if switching {
            _ = try #require(sessions.openPane(second.id, window: nil))
        } else {
            await sessions.closePane(pane)
        }
        model.scene(.background)

        try #require(held.count == 1)
        let work = held[0].0
        let finished = Counter()
        Task { await work(); finished.count += 1 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(finished.count == 0)
        server.releaseOpens()
        #expect(await eventually { finished.count == 1 })
        #expect(server.seen.commands.contains { $0.contains("presence") && $0.contains(left) && $0.contains("--close") })
        let next = try #require(second.panes.first?.identity.uuidString)
        let marks = server.seen.commands.filter { $0.contains("presence") && $0.contains(next) }
        #expect(marks.last.map { $0.contains("--close") } ?? true)
        held[0].1()
    }

    @Test func aReturnToTheFrontDuringTheHandBackReopensThePaneAndKeepsTheCatalog() async throws {
        defer { removeKey() }
        var held: [(() async -> Void, () -> Void)] = []
        let model = model { held.append(($0, $1)) }
        let (server, link, _) = try await shown(model)
        defer { server.stop() }
        let sessions = try #require(model.sessions[store.hosts[0].id])
        #expect(await eventually { server.streamsOpened == 2 })

        model.scene(.background)
        await held[0].0()
        model.scene(.active)
        held[0].1()

        #expect(link.state == .connected)
        #expect(sessions.catalogs.first?.snapshot != nil)
        #expect(await eventually { server.streamsOpened == 3 })
        link.suspend()
    }
}

@MainActor
final class Counter {
    var count = 0
}
