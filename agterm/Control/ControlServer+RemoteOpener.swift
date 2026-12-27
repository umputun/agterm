import Foundation
import os
import agtermCore

private let openerLogger = Logger(subsystem: "com.umputun.agterm", category: "RemoteOpener")

extension ControlServer {
    /// receiveLinkSnapshot copies the file an origin offered for a click this Mac booked, then runs the click's rule
    /// on the copy or, for a save, asks where to put it. The offer is checked before anything is fetched, and the bytes
    /// against the offered size as they arrive; an offer for no booked click, another stream or another name is dropped.
    func receiveLinkSnapshot(_ snapshot: PresentationLinkSnapshot, forSession id: UUID) {
        guard let connection = remoteConnectionIDs[id] else { return }
        let click = snapshot.click
        let opener: (rule: FileOpener, line: Int?)?
        if let (entry, rule) = remoteOpeners.accept(snapshot, connection: connection, session: id) {
            opener = (rule, entry.line)
        } else if let save = remoteOpeners.acceptSave(snapshot, connection: connection, session: id) {
            opener = nil
            showSaveProgress(save, name: snapshot.name)
        } else {
            return
        }
        guard let host = library.store(forSession: id)?.session(withID: id)?.remoteHost else { return failOpener(click) }
        let pool = catalogPool(forSession: id)
        let user = "opener:\(click)"
        let path = pool.flatMap { $0.lease(user) }
        guard let argv = try? RemoteSession.pageServeCommand(host: host, token: snapshot.token, controlPath: path) else {
            pool?.release(user)
            return failOpener(click)
        }
        let channel = PageServeClient()
        remoteOpeners.begin(click, channel: channel) { pool?.release(user) }
        let launcher = pageLauncher
        if let pool, let path {
            Task { @MainActor [weak self] in
                let ready = await pool.ready(path)
                guard let self, remoteOpeners.transfers(click, on: channel) else { return }
                guard ready else { return failOpener(click, saving: .connectionLost) }
                channel.start(argv, launcher: launcher)
            }
        } else {
            channel.start(argv, launcher: launcher)
        }
        Task { @MainActor [weak self] in
            await self?.copySnapshot(snapshot, opener: opener, channel: channel, host: host)
        }
    }

    // a nil opener is a save
    private func copySnapshot(_ snapshot: PresentationLinkSnapshot, opener: (rule: FileOpener, line: Int?)?,
                              channel: PageServeClient, host: String) async {
        let click = snapshot.click
        let openers = remoteOpeners
        var data = Data()
        do {
            let resource = try await channel.fetch(snapshot.name) { openers.transfers(click, on: channel) }
            for try await chunk in resource.chunks {
                data.append(chunk)
                guard data.count <= snapshot.size else { throw OpenerStaging.Failure.sizeMismatch }
            }
            guard data.count == snapshot.size else { throw OpenerStaging.Failure.sizeMismatch }
        } catch {
            openerLogger.notice("snapshot of \(snapshot.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            let reason: RemoteLinkRefusal = switch error as? PageServeClient.Failure {
            case .closed: .connectionLost
            case .refused(SnapshotServeStream.unreadable): .unreadable
            default: .snapshotFailed
            }
            return failOpener(click, saving: reason)
        }
        guard openers.transfers(click, on: channel) else { return }
        openers.endTransfer(click)
        let staging = openers.staging
        let bytes = data
        let saves = opener == nil
        let staged = await Task.detached(priority: .userInitiated) {
            Result { try staging.stage(name: snapshot.name, data: bytes, size: snapshot.size, save: saves) }
        }.value
        guard case .success(let path) = staged else { return failOpener(click) }
        guard let opener else {
            guard openers.finish(click) != nil, let save = openers.takeSave(click) else { return staging.remove(path) }
            return await saveCopy(path, save)
        }
        let surface = openers.surface(for: click)
        guard openers.finish(click) != nil, let surface else { return staging.remove(path) }
        let location = LinkPolicy.LinkLocation(path: path, line: opener.line)
        if openers.launch(opener.rule, location, surface, host) != nil { staging.remove(path) }
    }

    /// failOpener reports a click whose snapshot could not be copied, once, by whichever path retires it first; `saving`
    /// is the reason a save shows.
    func failOpener(_ click: UUID, saving reason: RemoteLinkRefusal = .snapshotFailed) {
        guard let entry = remoteOpeners.finish(click) else { return }
        reportOpener(entry, saving: reason)
    }

    private func reportOpener(_ entry: PendingOpenerClicks.Entry, saving reason: RemoteLinkRefusal) {
        if let save = remoteOpeners.takeSave(entry.click) { return reportSave(save, reason) }
        refuseRemoteLinkClick(.snapshotFailed, session: entry.session)
    }

    /// tickRemoteOpeners fails the snapshots whose transfer outlived the read deadline and the saves nothing answered.
    func tickRemoteOpeners() {
        for entry in remoteOpeners.overdue() { reportOpener(entry, saving: entry.inFlight ? .snapshotFailed : .noAnswer) }
    }

    /// renewOpenerConnection ends the clicks booked on `id`'s current stream, so a later stream's offers never match them,
    /// and reports each snapshot and save it cut off: the row stays, and nothing else answers that click.
    func renewOpenerConnection(_ id: UUID) {
        if let connection = remoteConnectionIDs[id] {
            for entry in remoteOpeners.teardown(connection: connection) { reportOpener(entry, saving: .connectionLost) }
        }
        remoteConnectionIDs[id] = UUID()
    }

    /// endOpenerConnection ends the clicks of a row that goes away. Only a save is reported, since its user still waits
    /// for the file, as a notification, since a panel would go with the row; and not when every row stops with the app
    /// (`quietly`).
    func endOpenerConnection(_ id: UUID, quietly: Bool = false) {
        guard let connection = remoteConnectionIDs.removeValue(forKey: id) else { return }
        for entry in remoteOpeners.teardown(connection: connection) {
            guard let save = remoteOpeners.takeSave(entry.click), !quietly else { continue }
            save.hud.notify(RemoteLinkRefusal.connectionLost.message(host: save.host))
        }
    }
}
