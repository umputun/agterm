import agtermCore
import GhosttyKit
import Foundation

/// PanelAttachment is what a session panel's surface shows: `pane` of `shown`, drawn over `owner`.
struct PanelAttachment {
    let pane: SessionPanel.Pane
    weak var owner: Session?
    /// shown looks the session up each time: closing and reopening its window replaces the object under the same id.
    /// It finds nothing for a panel another host opened here.
    let shown: @MainActor () -> Session?
}

extension GhosttySurfaceView {
    // MARK: - Pane role

    /// `TerminalSurface` conformance: the model calls this when the primary pane exits and this split (right)
    /// pane is promoted to the session's sole pane. Clearing `isSplitPane` routes subsequent
    /// `applyPwd`/`applyTitle` reports to the main `session.currentCwd`/`oscTitle`, not `splitCwd`/`splitTitle`.
    func promoteToPrimaryPane() {
        setPaneRole(.primary)
    }

    /// `TerminalSurface.childExitHeld`: the program exited and the surface still shows it.
    var childExitHeld: Bool { surface.map(ghostty_surface_process_exited) ?? false }

    /// `PaneRoleMutableSurface`: changes live routing only; the stable token and child environment stay baked.
    func setPaneRole(_ role: SwappablePaneRole) {
        isSplitPane = role == .split
    }

    /// `TerminalSurface.paneToken`: this surface's stable spawn identity, read straight back from the baked
    /// `AGTERM_PANE_ID` env value the shell also carries (empty for a surface spawned without a pane — the
    /// overlay / quick terminal). Distinct from the LIVE role (`isSplitPane`), which promotion flips; the
    /// token never changes, so `Session.paneRole(forToken:)` maps a status hook's `--pane-id` to the
    /// surface's CURRENT slot even after a promote + re-split (#199).
    var paneToken: String { env["AGTERM_PANE_ID"] ?? "" }

    /// leadIdentity keys this surface's zmx attachment in `ZmxLeadBook`: a panel pane attaches beside the pane it shows,
    /// so it has an identity of its own.
    var leadIdentity: UUID? { panelAttachment?.pane.id ?? UUID(uuidString: paneToken) }

    /// inputPane is the pane whose program takes this surface's keys, and its session when known. A panel another host
    /// opened here answers with the session it covers.
    var inputPane: (session: Session?, pane: UUID)? {
        if let panelAttachment { return (panelAttachment.shown() ?? panelAttachment.owner, panelAttachment.pane.sourcePane) }
        return UUID(uuidString: paneToken).map { (session, $0) }
    }

    /// The session whose live scratch this surface is, nil for every other surface.
    var scratchOwner: Session? {
        guard session == nil, let owner = watermarkSession, owner.scratchSurface === self else { return nil }
        return owner
    }

    var zmxSessionName: String? {
        guard backedByZmx, let paneIdentity = UUID(uuidString: paneToken) else { return nil }
        return ZmxSupport.daemonName(for: paneIdentity)
    }
}
