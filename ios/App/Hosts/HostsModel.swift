import agtermCore
import Foundation
import Observation
import SwiftUI
import UIKit

/// HostsModel ties the host store to one live link per host and follows the app between foreground and background.
@MainActor
@Observable
final class HostsModel {
    let store: HostStore
    private(set) var links: [Host.ID: HostLink] = [:]
    private(set) var sessions: [Host.ID: HostSessions] = [:]

    @ObservationIgnored private var keySource: DeviceKeySource?
    @ObservationIgnored private weak var enrolling: Pairing?
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var sceneChanges = 0
    @ObservationIgnored private let loadKey: () throws -> DeviceKey
    @ObservationIgnored private let holdBackground: BackgroundHold

    /// BackgroundHold runs work after the app left the screen, then `finish` once the work ended or the time ran out.
    typealias BackgroundHold = @MainActor (_ work: @escaping @MainActor () async -> Void,
                                           _ finish: @escaping @MainActor () -> Void) -> Void

    init(store: HostStore, loadKey: @escaping () throws -> DeviceKey = { try DeviceKey.loadOrCreate() },
         holdBackground: @escaping BackgroundHold = HostsModel.backgroundTask) {
        self.store = store
        self.loadKey = loadKey
        self.holdBackground = holdBackground
        sync()
    }

    /// deviceKey returns this iPhone's key, creating it the first time it is shown.
    func deviceKey() throws -> DeviceKey {
        try keys().key
    }

    /// pairing makes the one pairing the app runs at a time; the scene suspends and resumes it with the links.
    func pairing(_ code: PairingCode) throws -> Pairing {
        let pairing = Pairing(code: code, store: store, keys: try keys(), deviceName: UIDevice.current.name) { [weak self] in self?.sync() }
        enrolling = pairing
        return pairing
    }

    /// scene keeps the links up only while the app is in front. An inactive scene, as under a Face ID or permission
    /// prompt, keeps whatever attempt is running; backgrounding ends it, and coming back starts one fresh. A shown pane
    /// is handed back before its link goes, and a return to the front in the meantime keeps the link.
    func scene(_ phase: ScenePhase) {
        switch phase {
        case .active:
            foreground = true
            sceneChanges += 1
            for link in links.values { link.start() }
            enrolling?.resume()
            for pane in sessions.values.compactMap(\.pane) { Task { await pane.resume() } }
        case .background:
            foreground = false
            sceneChanges += 1
            let change = sceneChanges
            enrolling?.suspend()
            let panes = sessions.values.compactMap(\.pane)
            guard !panes.isEmpty else { return suspendLinks() }
            holdBackground({ [weak self] in
                for pane in panes {
                    guard let self, change == sceneChanges else { return }
                    await pane.leave()
                }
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
        let task = UIApplication.shared.beginBackgroundTask(withName: "agterm.handback") { done.fire(()) }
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

    func remove(_ host: Host) throws {
        links[host.id]?.suspend()
        sessions[host.id]?.forget()
        try store.remove(host.id)
        sync()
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
            link.onConnected = { [weak served] in served?.connected() }
            links[host.id] = link
            sessions[host.id] = served
            if foreground { link.start() }
        }
    }

    private func keys() throws -> DeviceKeySource {
        if let keySource { return keySource }
        let source = DeviceKeySource(key: try loadKey())
        keySource = source
        return source
    }
}
