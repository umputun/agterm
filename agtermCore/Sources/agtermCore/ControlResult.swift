import Foundation

/// The successful payload: a new/affected id for mutating commands, a tree for `tree`, the selected text
/// for `session.copy`. All optional.
public struct ControlResult: Codable, Sendable, Equatable {
    public var id: String?
    /// Applied window frame dimensions in integer points, echoed by `window.resize`.
    public var width: Int?
    public var height: Int?
    public var tree: ControlTree?
    public var text: String?
    public var windows: [ControlWindowNode]?
    /// The overlay program's exit status for `session.overlay.result` (nil until the program exits).
    public var exitCode: Int?
    /// A count payload for commands whose result is a number: the keymap-diagnostic count for
    /// `keymap.reload`; the ghostty config-diagnostic count for `config.reload` (across ALL config sources,
    /// not just the agterm-scoped `ghostty.conf` — libghostty diagnostics carry no source-file attribution);
    /// and `session.search`'s total match count (whose "N of M" display string rides in `text`).
    public var count: Int?
    /// Number of things actually changed: sessions for a batch mutation (`session.close`/`session.move`),
    /// daemons killed for `zmx.prune`. Separate from `count`, whose CLI rendering is specific to
    /// diagnostics/search results.
    public var affected: Int?
    /// The current/affected theme name for `theme.set` (echo) and `theme.list` (current); nil =
    /// ghostty's built-in colors ("default ghostty"), distinct from the seeded `agterm` app default.
    public var theme: String?
    /// The available bundled theme names for `theme.list`.
    public var themes: [String]?
    /// The applied primary-pane split fraction echoed by `session.resize`, after clamping / a relative nudge.
    public var ratio: Double?
    /// The STORED sidebar divider position echoed by `sidebar.width`, after clamping - not a measured
    /// realized width, which a host laying the divider out under its own rounding and minimum can differ
    /// from. Without the echo a caller cannot tell an out-of-range request from an honored one, both
    /// answering ok.
    public var sidebarWidth: Double?
    /// pane is the pane session.restore wrote, session.text read or session.type typed into, or the anchor
    /// ask.open resolved. The first three report it on every success, the default-pane paths included.
    public var pane: String?
    /// The light/dark syncing state for `theme.set`/`theme.list`, from the stored theme: `sync` = whether it
    /// is ghostty's dual `light:,dark:` form (the terminal tracks the macOS appearance), `light`/`dark` its
    /// sides. While syncing `theme` is absent; otherwise `theme` is the plain single theme, these absent.
    public var sync: Bool?
    public var light: String?
    public var dark: String?
    /// A page from the app-run event ring, present for `events.read` success and cursor errors.
    public var events: ControlEventBatch?
    /// The resolved keymap plus the live menu key equivalents, for `keymap.list`.
    public var keymap: ControlKeymap?
    /// The hook definitions and their live state, for `hooks.list`.
    public var hooks: ControlHooks?
    /// The current or terminal picker outcome for `pick.result`.
    public var pick: ControlPickResult?
    /// ask is the current or terminal dialog outcome for ask.result.
    public var ask: ControlAskResult?
    /// token is what a held `ask.agent` returns, which the same call's next `ask.agent` passes back.
    public var token: String?
    /// The addressed surface's cursor position for `surface.cursor`.
    public var cursor: ControlCursor?
    /// document is what an HTML overlay shows, as `session.overlay.page` read it.
    public var document: ControlPageDocument?
    /// The app serving this socket, for `version`. The same value `tree` carries.
    public var app: AppIdentity?
    /// The build metadata of the bundle on disk, for `version`. Omitted when it cannot be read, which
    /// means unknown, never "same as `app`".
    public var installed: AppIdentity?
    /// headless is true on `version` from agterm-server, where a pane's own untargeted pick belongs to its
    /// session rather than to a window; a Mac app omits it.
    public var headless: Bool?
    /// versions is what agterm-server advertises on `version`; a Mac app omits it.
    public var versions: CatalogVersions?
    /// macCatalog is what a Mac app serving remote windows advertises on `version`, apart from `versions`, so a viewer
    /// predating Mac origins still reads a Mac as one it cannot open.
    public var macCatalog: CatalogVersions?
    /// receipt answers a command sent with an operation id, and `catalog.op`.
    public var receipt: CatalogReceipt?
    /// The restore-mode policy for `restore.mode`, and the header `zmx list` repeats so its rows can be
    /// read without a second call.
    public var restore: ControlRestoreStatus?
    /// The daemon inventory for `zmx list`.
    public var zmx: ControlZmxInventory?
    /// Another machine's attachable sessions, for `zmx tree`.
    public var remote: ControlRemoteTree?
    /// What `zmx.reset` confirmed: the sessions and panes it will reset at the next launch.
    public var liveReset: ControlLiveResetStatus?
    /// The page `session.overlay.open --html` opened, which `session.overlay.result --page` reads back.
    public var pageID: String?
    /// A remote companion's page ID on the origin, used to match page events there.
    public var originPageID: String?
    /// A page's selector outcome for `session.overlay.result --page`.
    public var pageOutcome: ControlHtmlPageOutcome?
    /// restart is what `session.restart` replaced: the pane's stable id and its shell before and after.
    public var restart: ControlRestartReceipt?
    /// The Recent Closed entries for `recent.list`, newest first.
    public var recent: [ControlRecentItem]?
    /// What `recent.open` reopened and where.
    public var recentOpen: ControlRecentOpen?
    /// Whether `session.close --undoable` left the close undoable; absent for a plain close.
    public var undoable: Bool?
    /// The new companion's parent id, the receipt a companion creation answers with.
    public var parent: String?
    /// Every session id `session.close` closed, a parent's companions included.
    public var closed: [String]?
    /// recentID is the Recent Closed entry a single-target `session.close` wrote, which `recent.open` takes.
    public var recentID: String?
    /// undoID names an undoable close's pending record, which `session.undo` takes while the grace lasts.
    public var undoID: String?
    /// The page a `session.companion.page.attach` handed out, token included.
    public var companionPage: PresentationPage?
    /// messageID is the id every copy of a `msg.send` shares.
    public var messageID: String?
    /// delivered and rejected are `msg.send`'s per-recipient results.
    public var delivered: [String]?
    public var rejected: [MessageRejection]?
    /// messages are the oldest of the reader's mailbox; remaining counts the pending ones left out.
    public var messages: [BusMessage]?
    public var remaining: Int?
    /// acked names the messages removed, present on every `msg.ack` and `msg.read --ack` reply, empty included.
    public var acked: [String]?
    public var remoteGroup: ControlRemoteGroup?
    /// updates is the Sparkle schedule on `version`, omitted by a build with no update feed.
    public var updates: ControlUpdateStatus?
    public var remotes: ControlRemoteList?
    /// insert is `unconfirmed` on an `insert` refusal sent after `insertText:` when delivery could not be
    /// confirmed: the field may have changed. `unsubmitted`: the field holds the text and Return was not pressed.
    public var insert: String?
    /// review is the review a `review.*` command opened, changed or read.
    public var review: ControlReview?
    /// value is what a `session.overlay.call` handler answered; `.null` is an explicit JSON null, nil a missing value.
    public var value: ControlJSON?

    public init(id: String? = nil, tree: ControlTree? = nil, text: String? = nil,
                windows: [ControlWindowNode]? = nil, exitCode: Int? = nil, count: Int? = nil,
                affected: Int? = nil,
                theme: String? = nil, themes: [String]? = nil, ratio: Double? = nil,
                sidebarWidth: Double? = nil, pane: String? = nil,
                sync: Bool? = nil, light: String? = nil, dark: String? = nil,
                events: ControlEventBatch? = nil, keymap: ControlKeymap? = nil, hooks: ControlHooks? = nil,
                pick: ControlPickResult? = nil, ask: ControlAskResult? = nil, cursor: ControlCursor? = nil,
                app: AppIdentity? = nil, restore: ControlRestoreStatus? = nil,
                zmx: ControlZmxInventory? = nil, remote: ControlRemoteTree? = nil,
                liveReset: ControlLiveResetStatus? = nil,
                width: Int? = nil, height: Int? = nil,
                pageID: String? = nil, originPageID: String? = nil, pageOutcome: ControlHtmlPageOutcome? = nil,
                restart: ControlRestartReceipt? = nil, installed: AppIdentity? = nil,
                recent: [ControlRecentItem]? = nil, recentOpen: ControlRecentOpen? = nil, undoable: Bool? = nil,
                parent: String? = nil, closed: [String]? = nil, recentID: String? = nil, undoID: String? = nil,
                companionPage: PresentationPage? = nil,
                messageID: String? = nil, delivered: [String]? = nil, rejected: [MessageRejection]? = nil,
                messages: [BusMessage]? = nil, remaining: Int? = nil, acked: [String]? = nil,
                remoteGroup: ControlRemoteGroup? = nil, macCatalog: CatalogVersions? = nil,
                updates: ControlUpdateStatus? = nil, remotes: ControlRemoteList? = nil, review: ControlReview? = nil) {
        self.review = review
        self.updates = updates
        self.remotes = remotes
        self.macCatalog = macCatalog
        self.messageID = messageID
        self.delivered = delivered
        self.rejected = rejected
        self.messages = messages
        self.remaining = remaining
        self.acked = acked
        self.companionPage = companionPage
        self.remoteGroup = remoteGroup
        self.parent = parent
        self.closed = closed
        self.recentID = recentID
        self.undoID = undoID
        self.undoable = undoable
        self.recent = recent
        self.recentOpen = recentOpen
        self.restart = restart
        self.installed = installed
        self.width = width
        self.height = height
        self.restore = restore
        self.zmx = zmx
        self.remote = remote
        self.liveReset = liveReset
        self.pageID = pageID
        self.originPageID = originPageID
        self.pageOutcome = pageOutcome
        self.id = id
        self.tree = tree
        self.text = text
        self.windows = windows
        self.exitCode = exitCode
        self.count = count
        self.affected = affected
        self.theme = theme
        self.themes = themes
        self.ratio = ratio
        self.sidebarWidth = sidebarWidth
        self.pane = pane
        self.sync = sync
        self.light = light
        self.dark = dark
        self.events = events
        self.keymap = keymap
        self.hooks = hooks
        self.pick = pick
        self.ask = ask
        self.cursor = cursor
        self.app = app
    }
}

private extension KeyedDecodingContainer {
    // keep an explicit null in result.value without changing how request arguments decode.
    func decodeIfPresent(_: ControlJSON.Type, forKey key: Key) throws -> ControlJSON? {
        guard contains(key) else { return nil }
        return try decodeNil(forKey: key) ? .null : decode(ControlJSON.self, forKey: key)
    }
}
