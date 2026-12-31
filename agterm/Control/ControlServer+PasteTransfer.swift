import Foundation
import agtermCore

extension ControlServer {
    /// pasteText is the text a paste of `offer` inserts into `surface` once its files or image are copied: an image is
    /// saved on this Mac for a program running here, and files or an image go to the origin for one running there. The
    /// copy shows in a panel over the pane's row, and a failure there or as a notification.
    func pasteText(_ offer: PasteOffer, for surface: GhosttySurfaceView) async -> Result<String, PasteFailure> {
        let hud = pasteHud(row: pasteRow(surface))
        let result = if let origin = surface.linkClickRemoteSession {
            await copyToOrigin(offer, row: origin, hud: hud).map { paths in
                if case .image = offer.action { return ShellEscape.path(paths[0]) }
                return offer.insertText(filePaths: paths) ?? ""
            }
        } else {
            await stageImage(offer).map(ShellEscape.path)
        }
        switch result {
        case .success: hud.close()
        case .failure(let failure): hud.fail(failure.reason)
        }
        return result
    }

    /// pageFilePaths answers the paths an accepting page in session `row` is handed for `offer`: copied to the row's
    /// origin for a page shown for another Mac (`viaOrigin`), else the dropped files themselves or the image saved here.
    /// The copy's progress shows over the row only while no page holds its slot; a failure is the caller's to show,
    /// once it knows the page still waits.
    func pageFilePaths(_ offer: PasteOffer, row: UUID, viaOrigin: Bool) async -> Result<[String], PasteFailure> {
        let hud = pasteHud(row: row)
        defer { hud.close() }
        if viaOrigin { return await copyToOrigin(offer, row: row, hud: hud) }
        if case .image = offer.action { return await stageImage(offer).map { [$0] } }
        return offer.fileURLs.isEmpty ? .failure(PasteFailure("nothing to paste")) : .success(offer.filePaths)
    }

    /// reportPasteRefusal shows why a paste into `surface` did nothing, over its row or as a notification.
    func reportPasteRefusal(_ reason: String, for surface: GhosttySurfaceView) {
        pasteHud(row: pasteRow(surface)).fail(reason)
    }

    /// reportPageFileRefusal shows why a drop or paste on a page in session `row` delivered nothing, over the row or,
    /// while a page holds its slot, as a notification.
    func reportPageFileRefusal(_ reason: String, row: UUID) {
        pasteHud(row: row).fail(reason)
    }

    private func pasteRow(_ surface: GhosttySurfaceView) -> UUID? {
        // the row a panel shows can be off screen, so its messages go where the panel is
        surface.panelAttachment?.owner?.id ?? surface.linkClickRemoteSession ?? surface.session?.id ?? surface.scratchOwner?.id ?? surface.focusSession?.id
    }

    private func pasteHud(row: UUID?) -> RemoteAttachHud {
        let window = row.flatMap { library.store(forSession: $0) }.flatMap { library.windowID(for: $0) }
        // a backstop only, since the paste ends its own panel: reading the files to copy has no time limit
        return RemoteAttachHud(attacher: self, session: row?.uuidString, window: window?.uuidString ?? "", action: "Paste",
                               progressSeconds: 600)
    }

    private func stageImage(_ offer: PasteOffer) async -> Result<String, PasteFailure> {
        guard case .image(let image) = offer.action else { return .failure(PasteFailure("nothing to paste")) }
        let staging = PasteTransfer.shared.staging
        let name = PasteOffer.imageName(at: Date())
        return await Task.detached(priority: .userInitiated) {
            Result { try staging.stage(image: image, name: name) }
                .mapError { PasteFailure(PasteStaging.reason(for: $0)) }
        }.value
    }

    // the origin's paths, one for an image and one per file URL, so a short reply never lets a viewer path through
    private func copyToOrigin(_ offer: PasteOffer, row: UUID, hud: RemoteAttachHud) async -> Result<[String], PasteFailure> {
        guard let host = library.store(forSession: row)?.session(withID: row)?.remoteHost else {
            return .failure(PasteFailure("the origin cannot be reached for this paste"))
        }
        let pool = catalogPool(forSession: row)
        let user = "paste:\(UUID().uuidString)"
        let controlPath = pool?.lease(user)
        defer { pool?.release(user) }
        // without its master the copy's own ssh would log in itself
        if let pool, let controlPath, await !pool.ready(controlPath) {
            return .failure(PasteFailure("the origin cannot be reached for this paste"))
        }
        guard let command = try? RemoteSession.pasteReceiveCommand(host: host, controlPath: controlPath) else {
            return .failure(PasteFailure("the origin cannot be reached for this paste"))
        }
        hud.progress("copying to \(host)")
        let runner = PasteTransfer.shared.runner
        let reply = await Task.detached(priority: .userInitiated) {
            await Self.send(offer, command: command, runner: runner)
        }.value
        guard let paths = reply.paths else { return .failure(PasteFailure(reply.error ?? "the paste could not be copied")) }
        let expected = if case .image = offer.action { 1 } else { offer.fileURLs.count }
        return paths.count == expected ? .success(paths) : .failure(PasteFailure("the origin answered for a different paste"))
    }

    /// send bundles `offer` into a private temporary file and runs `command` with it on standard input, allowing 15
    /// seconds plus one per megabyte. The file goes on every outcome.
    nonisolated private static func send(_ offer: PasteOffer, command: [String],
                                         runner: any RemoteInputCommandRunner) async -> PasteStaging.Reply {
        let entries: [PasteBundle.Entry]
        let bundle: URL
        do {
            entries = switch offer.action {
            case .image(let image): try PasteBundle.entries(image: image, name: PasteOffer.imageName(at: Date()))
            default: try PasteBundle.entries(files: offer.fileURLs)
            }
            bundle = try PasteBundle.temporaryFile(entries)
        } catch {
            return PasteStaging.Reply(error: PasteStaging.reason(for: error))
        }
        defer { try? FileManager.default.removeItem(at: bundle.deletingLastPathComponent()) }
        let megabytes = Double(entries.reduce(0) { $0 + $1.header.size }) / 1_000_000
        return PasteStaging.Reply(result: await runner.run(command, deadline: 15 + megabytes, input: bundle))
    }
}
