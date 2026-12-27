import AppKit
import os
import agtermCore

private let saveLogger = Logger(subsystem: "com.umputun.agterm", category: "RemoteSave")

/// RemoteSave is one ⌘⌥-click on a file another host holds, from the click until its copy is ready to save or failed:
/// the host and the path as clicked, which the dialog shows, the clicked window and the panel over the clicked row.
@MainActor
struct RemoteSave {
    let host: String
    let raw: String
    let session: UUID
    let hud: RemoteAttachHud
    private(set) weak var window: NSWindow?

    init(host: String, raw: String, session: UUID, hud: RemoteAttachHud, window: NSWindow?) {
        self.host = host
        self.raw = raw
        self.session = session
        self.hud = hud
        self.window = window
    }

    /// maxShownPath bounds the clicked path in the dialog, whose middle is cut past it.
    private static let maxShownPath = 300

    /// source names the file for the dialog: two paths can end in the same name.
    var source: String {
        let half = Self.maxShownPath / 2
        let path = raw.count > Self.maxShownPath ? "\(raw.prefix(half))…\(raw.suffix(half))" : raw
        return "\(path) on \(host)"
    }

    /// showsPanel is false when a panel over the row would close by itself unseen: its window is minimized, hidden,
    /// covered or on another Space, or a sheet lies over it.
    var showsPanel: Bool {
        guard let window else { return true }
        return window.occlusionState.contains(.visible) && window.attachedSheet == nil
    }

    /// choose asks where to save the copy, in a sheet on the clicked window or, once that is gone, in a panel of its
    /// own; nil when the user cancels.
    static func choose(_ save: RemoteSave, name: String) async -> URL? {
        let panel = NSSavePanel()
        panel.message = save.source
        panel.nameFieldStringValue = name
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let answer = if let window = save.window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.url : nil
    }

    /// alert tells why a save failed in a sheet on the clicked window; false when that window is gone.
    static func alert(_ save: RemoteSave, text: String) -> Bool {
        guard let window = save.window, window.isVisible else { return false }
        let alert = NSAlert()
        alert.messageText = "The file was not saved"
        alert.informativeText = "\(save.source): \(text)"
        alert.beginSheetModal(for: window)
        return true
    }
}

extension ControlServer {
    /// saveProgressSeconds outlasts the longest copy, which `PendingOpenerClicks.readDeadline` ends, so the panel closes
    /// with the copy; a row closed meanwhile still drops it.
    private static let saveProgressSeconds = PendingOpenerClicks.readDeadline + 10

    /// saveRemoteLinkClick asks the origin of an attached pane for the file a path clicked there names, to save it
    /// here. It shows no page, so it goes out whatever covers the session, and it reports every failure itself.
    func saveRemoteLinkClick(_ click: RemoteLinkClick, surface: GhosttySurfaceView?) {
        guard let store = library.store(forSession: click.session), let row = store.session(withID: click.session),
              let host = row.remoteHost else { return }
        let hud = RemoteAttachHud(attacher: self, session: click.session.uuidString,
                                  window: library.windowID(for: store)?.uuidString ?? "", action: "Save",
                                  progressSeconds: Self.saveProgressSeconds)
        let save = RemoteSave(host: host, raw: click.raw, session: click.session, hud: hud, window: surface?.window)
        switch row.remotePresentation?.connection {
        case .connecting, .failed: return reportSave(save, .connectionLost)
        case .unsupported: return reportSave(save, .saveUnsupported)
        case .connected, nil: break
        }
        let client = remoteClients[click.session]
        switch store.linkClickRequest(click, originSupportsClick: client?.originSupports(PresentationHub.linkSaveKind) == true,
                                      hidden: false, originTakesLeads: client?.claimsLead == true) {
        case .failure(let reason): reportSave(save, reason == .originTooOld ? .saveUnsupported : reason)
        case .success(var frame):
            guard let connection = remoteConnectionIDs[click.session],
                  let booked = remoteOpeners.record(save, connection: connection) else { return reportSave(save, .unreadable) }
            frame.click = booked
            frame.save = true
            client?.answer(.linkClick(frame))
        }
    }

    /// refuseSave reports the origin's refusal of `click` when that click was a save; false leaves it to the caller.
    func refuseSave(_ click: UUID, _ reason: RemoteLinkRefusal) -> Bool {
        guard remoteOpeners.save(for: click) != nil else { return false }
        failOpener(click, saving: reason)
        return true
    }

    /// showSaveProgress shows that the file of `save` is being copied, until the copy ends, in place of a refusal panel.
    func showSaveProgress(_ save: RemoteSave, name: String) {
        if showsRemoteLinkRefusal(save.session) { _ = closeHud(save.session.uuidString, window: nil) }
        save.hud.progress("copying \(name) from \(save.host)")
    }

    /// saveCopy asks where the finished copy at `path` goes and puts it there. The copy is removed either way.
    func saveCopy(_ path: String, _ save: RemoteSave) async {
        save.hud.close()
        let openers = remoteOpeners
        let staging = openers.staging
        let target = await openers.choose(save, (path as NSString).lastPathComponent)
        let result = await Task.detached(priority: .userInitiated) {
            defer { staging.remove(path) }
            return Result { try target.map { try staging.save(path, to: $0) } }
        }.value
        guard case .failure(let error) = result else { return }
        saveLogger.notice("saving \(path, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        reportSave(save, text: String(describing: error))
    }

    func reportSave(_ save: RemoteSave, _ reason: RemoteLinkRefusal) {
        reportSave(save, text: reason.message(host: save.host))
    }

    /// reportSave says why a save failed: in a panel over the row, in a sheet when that panel would not be seen, and as
    /// a notification when the window is gone too. The panel counts as a refusal panel, so a page or a mirrored HUD
    /// replaces it.
    private func reportSave(_ save: RemoteSave, text: String) {
        let id = save.session
        if let store = library.store(forSession: id), let windowID = library.windowID(for: store),
           guiTargetShown(id, in: store, windowID: windowID), !remotePanelCovered(id), save.showsPanel,
           store.session(withID: id)?.askCoversAnyPane != true,
           PickRegistry.shared.controller(for: windowID)?.modalPending != true,
           save.hud.failPanel(text) {
            remoteLinkRefusalHuds[id] = hudGeneration(session: id.uuidString)
            return
        }
        save.hud.close()
        if !remoteOpeners.alert(save, text) { save.hud.notify(text) }
    }
}
