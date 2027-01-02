import Foundation

extension Session {
    /// htmlOverlay is the page over the whole session: a page row's own, else the one in the session-wide slot. Which of
    /// the two it is, `AppStore.htmlPagePlace` answers.
    public var htmlOverlay: HtmlOverlay? {
        get { split.isPage ? split.page : coverPage }
        set { if split.isPage { split.setPage(newValue) } else { coverPage = newValue } }
    }

    /// overlayActive says the session-wide slot is occupied, by a covering program, session panel or page, or by a passive
    /// HUD, or that a page row has its page, which leaves no room for a cover.
    /// Where focus, coverage or input is decided, ask `coverOverlayVisible`, `programOverlayVisible` or
    /// `hudActive` instead. Ephemeral and control-channel only; a page row ignores a write.
    public var overlayActive: Bool {
        get { split.isPage ? split.hasPage : coverActive }
        set { if !split.isPage { coverActive = newValue } }
    }

    /// The cover's or the row's page's own solid background as `#rrggbb`, nil for the theme default; set by
    /// `--background-color`, read by the factory at creation. A cover's is cleared on close and never persisted.
    /// Independent of `backgroundWatermark`: the overlay surface is not wired to the session.
    public var overlayBackgroundColor: String? {
        get { split.isPage ? split.pageBackgroundColor : coverBackgroundColor }
        set { if split.isPage { split.setPageBackgroundColor(newValue) } else { coverBackgroundColor = newValue } }
    }

    /// htmlOverlayActive means a page covers the session: it owns input like a program but has no terminal
    /// surface, zoom target or exit status, so it never counts as `programOverlayActive`.
    public var htmlOverlayActive: Bool { overlayActive && htmlOverlay != nil }

    /// coverOverlayActive says a program or page holds the session-wide slot, hidden or not, or a page row has its
    /// page; input exclusion asks `coverOverlayVisible`, terminal-surface questions `programOverlayActive`.
    public var coverOverlayActive: Bool { programOverlayActive || htmlOverlayActive }

    public func paneOverlayIsHtml(_ pane: OverlayPane) -> Bool { paneOverlay(pane)?.html != nil }

    /// pageSnapshot is the saved form of a local page row's page; nil for a terminal, a replica row, or a row
    /// whose page is not placed yet.
    public var pageSnapshot: PageSnapshot? {
        guard content == .page, remoteHost == nil, let htmlOverlay else { return nil }
        return PageSnapshot(overlay: htmlOverlay, backgroundColor: overlayBackgroundColor)
    }

    /// htmlCovers checks the slot a `--pane` command addresses, the session-wide one for nil.
    public func htmlCovers(_ pane: OverlayPane?) -> Bool {
        guard let pane else { return htmlOverlayActive }
        return paneOverlayIsHtml(pane)
    }

    /// htmlHidesTerminal says whether a page covers `pane`'s terminal; it stays for agterm-linux, whose font command calls it.
    public func htmlHidesTerminal(_ pane: StatusPane?) -> Bool { htmlOverlay(over: pane) != nil }

    /// htmlOverlay is the page covering the terminal a `--pane` font command addresses: the session-wide page
    /// covers both split panes and a shown scratch, a pane's page only that pane.
    public func htmlOverlay(over pane: StatusPane?) -> HtmlOverlay? {
        if htmlOverlayVisible { return pane != .scratch || scratchActive ? htmlOverlay : nil }
        let side: OverlayPane = switch pane {
        case .left, nil: .left
        case .right: .right
        case .scratch: .scratch
        }
        return paneOverlayVisible(side) ? paneOverlay(side)?.html : nil
    }

    /// topmostHtmlOverlay is the page that takes the keyboard when focus returns to this session, in the
    /// order `topmostSurface` resolves covers; nil when a terminal is on top.
    public var topmostHtmlOverlay: HtmlOverlay? {
        if htmlOverlayVisible { return htmlOverlay }
        if programOverlayVisible { return nil }
        return topmostOverlayPane.flatMap { paneOverlay($0)?.html }
    }

    /// reloadablePage is the page the reload_page chord reloads: the topmost page, unless an ask over the focused
    /// pane holds the keys. An ask on the other pane of a session-wide page does not.
    public var reloadablePage: HtmlOverlay? {
        askCovers(focusedPane) ? nil : topmostHtmlOverlay
    }

    /// searchablePage is the page Find opens in: a text, markdown or Files page no ask holds the keys over.
    public var searchablePage: HtmlOverlay? {
        reloadablePage.flatMap { [.text, .markdown, .files].contains($0.source.viewer) ? $0 : nil }
    }

    /// teardownOverlaySlot discards the session-wide occupant, or a page row's page, where the whole session goes away; a
    /// page has no surface, so tearing down `overlaySurface` alone would leave it running.
    public func teardownOverlaySlot() {
        forgetSessionCoverHolds()
        for review in openReviews { ReviewRegistry.shared.end(review.id, .cancelled, by: .control) }
        openReviews = []
        overlaySurface?.teardown()
        discardSessionPanel()
        HtmlOverlayReleases.shared.release(htmlOverlay)
        htmlOverlay = nil
    }

    // false when no slot of this session holds page `id`
    func updateHtmlOverlay(_ id: UUID, _ change: (inout HtmlOverlay) -> Void) -> Bool {
        if var page = htmlOverlay, page.id == id {
            change(&page)
            htmlOverlay = page
            return true
        }
        for pane in OverlayPane.allCases {
            guard var overlay = paneOverlay(pane), var page = overlay.html, page.id == id else { continue }
            change(&page)
            overlay.html = page
            setPaneOverlay(overlay, pane: pane)
            return true
        }
        return false
    }
}
