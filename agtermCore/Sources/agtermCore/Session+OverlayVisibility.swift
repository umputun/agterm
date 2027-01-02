import Foundation

/// OverlayVisibilityMode is what `session.overlay.hide|show|toggle` asks of the scoped overlays.
public enum OverlayVisibilityMode: String, Sendable {
    case hide, show, toggle
}

/// VisibleCover names what owns a session's keyboard instead of its terminal: a session-wide program or page,
/// or one over the focused pane or the shown scratch.
public enum VisibleCover: Equatable, Sendable {
    case session, focusedPane, scratch
}

/// OverlayVisibilityFailure is why a hide, show or toggle of a session's overlays refused.
public enum OverlayVisibilityFailure: Equatable, Sendable {
    case unknownSession, noOverlay, remote

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .unknownSession: return "no such session"
        case .noOverlay: return OverlayVisibilityError.noOverlay
        case .remote: return OverlayResultError.shownElsewhere
        }
    }
}

extension Session {
    /// sessionSlotShown says the session-wide occupant is drawn: not hidden by hand, and not under a pane
    /// overlay opened after it that is shown on a laid-out pane. `overlayHidden` stays the user's own choice.
    public var sessionSlotShown: Bool { !overlayHidden && !sessionCoverHeld }

    /// sessionCoverHeld: a pane overlay opened after the session-wide program or page is shown on a laid-out
    /// pane, so it draws above that cover. Local presentation only: a replica page still reports its own bit.
    var sessionCoverHeld: Bool {
        OverlayPane.allCases.contains { pane in
            paneOverlay(pane).map { $0.holdsSessionCover && !$0.hidden } == true && rendersPane(pane)
        }
    }

    /// coverOverlayVisible is `coverOverlayActive` minus a hidden occupant: the input-exclusion question.
    public var coverOverlayVisible: Bool { coverOverlayActive && sessionSlotShown }

    /// programOverlayVisible is `programOverlayActive` minus a hidden occupant.
    public var programOverlayVisible: Bool { programOverlayActive && sessionSlotShown }

    /// htmlOverlayVisible is `htmlOverlayActive` minus a hidden occupant.
    public var htmlOverlayVisible: Bool { htmlOverlayActive && sessionSlotShown }

    /// fullOverlayVisible is `fullOverlayActive` minus a hidden occupant: whether the panes are hidden.
    public var fullOverlayVisible: Bool { fullOverlayActive && sessionSlotShown }

    /// visibleCover is the cover owning the keyboard now, nil for the terminal itself. It changes only when what
    /// the user types into changes: a hidden overlay closing or the other pane's overlay toggling leaves it alone,
    /// unless that overlay keeps the session cover out of sight, and so does a pane overlay under the scratch.
    public var visibleCover: VisibleCover? {
        if coverOverlayVisible { return .session }
        return topmostOverlayPane.map { $0 == .scratch ? .scratch : .focusedPane }
    }

    /// searchPane is the split pane the terminal search is pinned to, nil for no search or one in the scratch.
    public var searchPane: OverlayPane? {
        guard let target = searchSurface, target !== scratchSurface else { return nil }
        return target === splitSurface ? .right : .left
    }

    /// searchSurfaceCovered says the surface the terminal search is pinned to is off screen: under a shown page,
    /// program or scratch, or hidden itself. The search stays open there and its bar returns with the surface.
    public var searchSurfaceCovered: Bool {
        if coverOverlayVisible { return true }
        if let target = searchSurface, target === scratchSurface { return !scratchActive || paneOverlayVisible(.scratch) }
        return searchPane.map { scratchActive || !rendersPane($0) || paneOverlayVisible($0) } ?? false
    }

    /// paneOverlayVisible says whether `pane` holds an overlay that covers it now.
    public func paneOverlayVisible(_ pane: OverlayPane) -> Bool { paneOverlay(pane).map { !$0.hidden } ?? false }

    /// overlayHidden reports the hidden bit of the slot `pane` addresses, the session-wide one for nil.
    public func overlayHidden(_ pane: OverlayPane?) -> Bool {
        guard let pane else { return overlayHidden }
        return paneOverlay(pane)?.hidden ?? false
    }

    /// hideableOverlaySlots lists the slots `pane` scopes that hold a program or page, nil standing for the
    /// session-wide slot; every slot of the session for a nil `pane`. A HUD, an ask and an origin-only
    /// remote reservation hold nothing that can be hidden, and neither does a page companion, whose page is the row.
    public func hideableOverlaySlots(_ pane: OverlayPane?) -> [OverlayPane?] {
        if let pane { return paneOverlay(pane) == nil ? [] : [pane] }
        return (coverOverlayActive && content == .terminal ? [nil] : []) + OverlayPane.allCases.filter { paneOverlay($0) != nil }
    }

    /// anyOverlayShown says a slot `pane` scopes holds a program or page that is not hidden: what a toggle hides.
    /// A page shown on the presenting Mac counts by its pending request, else by what that Mac last reported.
    public func anyOverlayShown(_ pane: OverlayPane?) -> Bool {
        hideableOverlaySlots(pane).contains { !overlayHidden($0) }
            || remotePageSlots(pane).contains { $0.page?.effectiveHidden == false }
    }

    /// displayedPanes are the terminals whose overlays the user can see: the scratch alone while it is up, else the
    /// split sides laid out.
    var displayedPanes: [OverlayPane] { scratchActive ? [.scratch] : renderedPanes }

    /// displayedOverlaySlots lists what the user's own hide and show acts on: the session-wide slot and the displayed
    /// panes', hidden or not, and none under a panel another Mac shows over the session. An overlay presented on another
    /// Mac is not in front of this user; a control call without `--pane` takes it, and every other slot.
    public var displayedOverlaySlots: [OverlayPane?] {
        guard remoteOverlays.slot(nil)?.panel == nil else { return [] }
        let panes = displayedPanes
        return hideableOverlaySlots(nil).filter { $0.map(panes.contains) ?? true }
    }

    /// displayedOverlayShown says the user's toggle would hide: something it acts on is drawn.
    public var displayedOverlayShown: Bool { displayedOverlaySlots.contains { !overlayOutOfSight($0) } }

    /// displayedOverlayHidden says something the user's toggle acts on is out of sight.
    public var displayedOverlayHidden: Bool { displayedOverlaySlots.contains { overlayOutOfSight($0) } }

    /// overlayVisibilityText is the state `session overlay hide|show|toggle` answers with. A page session's page is
    /// never hidden, though `anyOverlayShown` leaves it out as nothing a toggle could hide.
    public func overlayVisibilityText(_ pane: OverlayPane?) -> String {
        (pane == nil && content == .page) || anyOverlayShown(pane) ? "shown" : "hidden"
    }

    /// remotePageSlots lists the reserved slots `pane` scopes that hold a page shown on the presenting Mac; every
    /// such slot for a nil `pane`.
    func remotePageSlots(_ pane: OverlayPane?) -> [RemoteOverlaySlot] {
        remoteOverlays.slots.filter { $0.page != nil && (pane == nil || $0.pane == pane) }
    }

    /// overlayOutOfSight says the slot `pane` addresses holds an occupant that is not drawn now, by hand or, for
    /// the session-wide slot, under a pane overlay opened after it: what the local read-back reports as hidden.
    public func overlayOutOfSight(_ pane: OverlayPane?) -> Bool {
        pane == nil ? !sessionSlotShown : overlayHidden(pane)
    }

    /// hiddenOverlayNames is the tree's `hiddenOverlays`: the slots out of sight as `session`, `left`, `right`, `scratch`, a
    /// remote page counted as its presenter reports it.
    public var hiddenOverlayNames: [String] {
        let remote = remotePageSlots(nil).filter { $0.page?.hidden == true }.map(\.pane)
        let hidden = hideableOverlaySlots(nil).filter { overlayOutOfSight($0) } + remote
        return ([nil] + OverlayPane.allCases).filter(hidden.contains).map { $0?.rawValue ?? "session" }
    }

    /// forgetSessionCoverHolds drops every pane overlay's hold once the cover it was opened over leaves, so a
    /// later cover is not kept out of sight by overlays that predate it.
    func forgetSessionCoverHolds(of panes: [OverlayPane] = OverlayPane.allCases) {
        for pane in panes where paneOverlay(pane)?.holdsSessionCover == true {
            self[keyPath: pane.overlaySlot]?.holdsSessionCover = false
        }
    }

    func setOverlayHidden(_ hidden: Bool, slot pane: OverlayPane?) {
        if let review = (pane.map { paneOverlay($0)?.html } ?? htmlOverlay)?.source.reviewID {
            ReviewRegistry.shared.setPanel(of: review) { $0.hidden = hidden }
        }
        guard let pane else {
            overlayHidden = hidden
            return
        }
        var overlay = paneOverlay(pane)
        overlay?.hidden = hidden
        setPaneOverlay(overlay, pane: pane)
    }

    /// overlayVisibilityRefusal names why `pane`'s scope holds nothing to hide: a remote reservation there
    /// is shown on another Mac, which alone can hide it.
    func overlayVisibilityRefusal(_ pane: OverlayPane?) -> OverlayVisibilityFailure {
        let reserved = pane.map { remoteOverlays.slot($0) != nil } ?? !remoteOverlays.slots.isEmpty
        return reserved ? .remote : .noOverlay
    }
}
