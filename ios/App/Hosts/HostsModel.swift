import agtermCore
import Foundation
import Observation
import SwiftUI
import UIKit
import UserNotifications

/// HostsModel ties the host store to one live link per host and follows the app between foreground and background.
@MainActor
@Observable
final class HostsModel {
    let store: HostStore
    private(set) var links: [Host.ID: HostLink] = [:]
    private(set) var sessions: [Host.ID: HostSessions] = [:]
    /// opening is the host a tapped alert opens; the host list shows it and clears it.
    var opening: Host.ID?
    /// showing is the session on screen, its terminal or its page, kept by the host list.
    @ObservationIgnored var showing: (host: Host.ID, session: UUID)?

    @ObservationIgnored private var keySource: DeviceKeySource?
    @ObservationIgnored private weak var enrolling: Pairing?
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var sceneChanges = 0
    /// early is an alert tapped while its host had no sessions, as when the phone's key could not be read yet.
    @ObservationIgnored private var early: PushAlert?
    @ObservationIgnored private let loadKey: () throws -> DeviceKey
    @ObservationIgnored private let holdBackground: BackgroundHold
    @ObservationIgnored private let notifications: Notifications
    @ObservationIgnored private var pushes: PushRegistrations?

    /// BackgroundHold runs work after the app left the screen, then `finish` once the work ended or the time ran out.
    typealias BackgroundHold = @MainActor (_ work: @escaping @MainActor () async -> Void,
                                           _ finish: @escaping @MainActor () -> Void) -> Void

    /// Notifications is iOS's side of alerts: what the user allowed (nil while undecided), the prompt, and asking APNs
    /// for this phone's token.
    struct Notifications {
        var allowed: @MainActor () async -> Bool?
        var ask: @MainActor () async -> Bool
        var register: @MainActor () -> Void

        static let live = Notifications(
            allowed: {
                switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
                case .notDetermined: nil
                case .denied: false
                default: true
                }
            },
            ask: { (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true },
            register: { UIApplication.shared.registerForRemoteNotifications() })
    }

    init(store: HostStore, loadKey: @escaping () throws -> DeviceKey = { try DeviceKey.loadOrCreate() },
         holdBackground: @escaping BackgroundHold = HostsModel.backgroundTask, notifications: Notifications = .live,
         enrollment: PushEnrollment = PushEnrollment(), pushKeychain: Keychain? = nil) {
        self.store = store
        self.loadKey = loadKey
        self.holdBackground = holdBackground
        self.notifications = notifications
        let effects = PushRegistrations.Effects(
            hosts: { [store] in store.hosts.map(\.id) },
            register: { token, host in await enrollment.register(token: token, host: host) },
            connected: { [weak self] id in self?.links[id]?.state == .connected },
            file: { [weak self] wanted, id in await self?.file(wanted, on: id) ?? false })
        pushes = pushKeychain.map { PushRegistrations(effects: effects, keychain: $0) } ?? PushRegistrations(effects: effects)
        sync()
    }

    /// banners tells whether an alert arriving while the app is open shows: not for the session already on screen.
    func banners(_ alert: PushAlert) -> Bool {
        showing?.host != alert.host || showing?.session != alert.session
    }

    /// open routes a tapped alert to its host's list; an alert for a removed host leaves the app where it is.
    func open(_ alert: PushAlert) {
        guard let served = sessions[alert.host] else { return early = alert }
        early = nil
        served.alert = alert
        opening = alert.host
    }

    /// alerts follows what the user allowed: undecided with a host paired asks, allowed gets this phone's token, and a
    /// refusal clears every host's registration.
    func alerts() {
        Task {
            var allowed = await notifications.allowed()
            if allowed == nil, !store.hosts.isEmpty { allowed = await notifications.ask() }
            guard let allowed else { return }
            pushes?.permitted(allowed)
            if allowed { notifications.register() }
        }
    }

    /// received takes the APNs token for this phone, which iOS hands over after each registration.
    func received(token: Data) {
        pushes?.received(token.map { String(format: "%02x", $0) }.joined())
    }

    /// file hands a host what it should hold for this phone's alerts; true once the host confirmed exactly that.
    private func file(_ wanted: PushRegistrations.Wanted, on id: Host.ID) async -> Bool {
        guard let host = store.hosts.first(where: { $0.id == id }), let link = links[id] else { return false }
        return await file(wanted, to: host, over: link)
    }

    private func file(_ wanted: PushRegistrations.Wanted, to host: Host, over link: HostLink) async -> Bool {
        let clear = wanted == .clear
        guard let key = try? keys().publicKeyLine,
              let argv = try? RemoteSession.phonePushCommand(host: host.address, key: key, clear: clear) else { return false }
        var input: Data?
        if case .set(let registration, _) = wanted { input = Data(registration.registration.utf8) }
        let reply = await link.run(argv, stdin: input)
        let confirmed = clear ? #"{"push":false}"# : #"{"push":true}"#
        return reply.status == 0 && reply.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == confirmed
    }

    /// deviceKey returns this iPhone's key, creating it the first time it is shown.
    func deviceKey() throws -> DeviceKey {
        try keys().key
    }

    /// pairing makes the one pairing the app runs at a time; the scene suspends and resumes it with the links.
    func pairing(_ code: PairingCode, name: String) throws -> Pairing {
        let pairing = Pairing(code: code, store: store, keys: try keys(), deviceName: name) { [weak self] in
            self?.sync()
            self?.alerts()
        }
        enrolling = pairing
        return pairing
    }

    /// scene keeps the links up only while the app is in front. An inactive scene, as under a Face ID or permission
    /// prompt, keeps whatever attempt is running; backgrounding ends it, and coming back starts one fresh. A shown pane
    /// is left, and its host told the phone left it and any pane just closed, before its link goes; a return to
    /// the front in the meantime keeps the link.
    func scene(_ phase: ScenePhase) {
        switch phase {
        case .active:
            // a launch while the phone is locked cannot read the key, which leaves stored hosts without links
            sync()
            foreground = true
            sceneChanges += 1
            alerts()
            for link in links.values { link.start() }
            enrolling?.resume()
            for pane in sessions.values.compactMap(\.pane) { Task { await pane.resume() } }
        case .background:
            foreground = false
            sceneChanges += 1
            let change = sceneChanges
            enrolling?.suspend()
            let leaving = sessions.values.filter(\.needsLeave)
            guard !leaving.isEmpty else { return suspendLinks() }
            holdBackground({ [weak self] in
                guard let self else { return }
                // side by side, since iOS gives them all one short time
                let leaves = leaving.map { host in Task { await host.leaveForBackground(while: { change == self.sceneChanges }) } }
                for leave in leaves { await leave.value }
            }, { [weak self] in
                guard let self, change == sceneChanges else { return }
                suspendLinks()
            })
        default:
            break
        }
    }

    /// suspendLinks ends every catalog stream and connection; a return to the front starts them again.
    private func suspendLinks() {
        for served in sessions.values { served.pause() }
        for link in links.values { link.suspend() }
    }

    /// backgroundTask asks UIKit for the time `work` needs; when it runs out first, `finish` runs anyway.
    static func backgroundTask(_ work: @escaping @MainActor () async -> Void, _ finish: @escaping @MainActor () -> Void) {
        let done = Once<Void>()
        let task = UIApplication.shared.beginBackgroundTask(withName: "agterm.leave") { done.fire(()) }
        Task { @MainActor in
            Task { @MainActor in
                await work()
                done.fire(())
            }
            await done.wait()
            finish()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// remove forgets a host. A connected one is first asked to stop alerting this phone: the phone's key, and the
    /// registration filed with it, stay on the host. Another entry for the same machine and user shares the host's
    /// one registration for this phone, so that entry files its own again instead.
    func remove(_ host: Host) throws {
        try store.remove(host.id)
        pushes?.forget(host.id)
        sessions.removeValue(forKey: host.id)?.forget()
        let link = links.removeValue(forKey: host.id)
        let twins = store.hosts.filter { $0.hostKey == host.hostKey && $0.user == host.user }
        if let twin = twins.first(where: { links[$0.id]?.state == .connected }) ?? twins.first {
            Task {
                await pushes?.settled(host.id)
                link?.suspend()
                pushes?.refile(twin.id)
            }
            return
        }
        guard let link else { return }
        guard link.state == .connected else { return link.suspend() }
        Task {
            await pushes?.settled(host.id)
            _ = await file(.clear, to: host, over: link)
            link.suspend()
        }
    }

    /// sync gives every stored host a link and drops the links of removed ones.
    func sync() {
        for id in links.keys where !store.hosts.contains(where: { $0.id == id }) {
            links[id]?.suspend()
            links[id] = nil
            sessions[id]?.pause()
            sessions[id] = nil
        }
        for host in store.hosts where links[host.id] == nil {
            guard let keys = try? keys() else { continue }
            let store = store
            let link = HostLink(host: host, keys: keys) { seen in try? store.update(host.id) { $0.lastSeen = seen } }
            let served = HostSessions(hostID: host.id, link: link, store: store)
            link.onConnected = { [weak served, weak self] in
                served?.connected()
                self?.pushes?.connected(host.id)
            }
            links[host.id] = link
            sessions[host.id] = served
            if foreground { link.start() }
        }
        if let early { open(early) }
    }

    private func keys() throws -> DeviceKeySource {
        if let keySource { return keySource }
        let source = DeviceKeySource(key: try loadKey())
        keySource = source
        return source
    }
}
