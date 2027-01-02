import Foundation

/// PresentationPageSource is a handed-over page's full source on the origin: a file the viewer fetches over the
/// page channel, with the grant that bounds which files it may ask for, or a complete URL it loads itself.
/// The image, markdown and text cases are pages the viewer builds itself from bytes it fetches over the channel;
/// they go only to a presenter listing `PresentationHub.pageContentKind`, since an older one fails the whole
/// stream on a case it cannot decode.
public enum PresentationPageSource: Codable, Equatable, Sendable {
    case file(path: String, grantRoot: String?)
    case url(String)
    /// image carries the picture's oriented pixel size, which the viewer turns into points for its own screen.
    case image(path: String, width: Int, height: Int)
    case markdown(path: String)
    case text(path: String, line: Int?)
    /// document goes only to a presenter also listing `PresentationHub.pageDocumentKind`, for the same reason.
    case document(path: String)
    /// pdf goes only to a presenter also listing `PresentationHub.pagePdfKind`, for the same reason.
    case pdf(path: String)
    /// forwarded is a URL on a headless origin's own loopback, which the presenter reaches through an ssh forward
    /// it opens; only a presenter listing `page.forward` is sent one.
    case forwarded(String)
    /// review goes only to a presenter listing `PresentationHub.pageReviewKind`; its channel carries the review itself.
    case review(id: UUID, title: String, format: ReviewFormat)
    /// folder goes only to a presenter listing `PresentationHub.pageFolderKind`; its channel answers `FolderRequest`.
    case folder(root: String)

    /// usesChannel says the viewer fetches this page over a page channel, which a single-use claim opens.
    public var usesChannel: Bool {
        switch self {
        case .url, .forwarded: return false
        case .file, .image, .markdown, .text, .document, .pdf, .review, .folder: return true
        }
    }

    /// isContent says this is a page the viewer builds from fetched bytes rather than loads as HTML.
    public var isContent: Bool {
        switch self {
        case .file, .url, .forwarded: return false
        case .image, .markdown, .text, .document, .pdf, .review, .folder: return true
        }
    }
}

/// PresentationPage asks the presenter to show a page the origin opened. `page` is the origin's page id, which
/// the presenter never reuses as its own; `token` claims the page channel and is single-use.
public struct PresentationPage: Codable, Equatable, Sendable {
    public var page: String
    public var token: String
    public var source: PresentationPageSource
    /// identity is the display text the identity strip shows, never used to load anything.
    public var identity: String
    public var chromeless: Bool
    public var javascript: Bool
    public var navigation: Bool
    public var browse: Bool
    public var persistent: Bool
    public var backgroundColor: String?
    /// pane is the origin's pane the page covers, nil for the session-wide slot.
    public var pane: PresentationPane?
    public var sizePercent: Int?
    public var width: Int?
    public var height: Int?
    public var follow: Bool
    /// markdownLinks is the link grant the origin froze at open; nil, and left out of the frame, for any other page.
    public var markdownLinks: MarkdownLinkGrant?
    /// textLog makes a text page a log page; sent only to a presenter listing `page.text`, which an older one ignores.
    public var textLog: TextLog?
    /// textSeed is the text state a page opens or, offered again, resumes with, applied before its first render and report.
    public var textSeed: PresentationTextState?
    /// offer numbers this hand-over under `offer.id`; every reply about it echoes it.
    public var offer: Int?
    /// acceptFiles is true for a page that takes dropped and pasted files as paths, and left out otherwise; only a
    /// presenter listing `page.accept` is handed one.
    public var acceptFiles: Bool?
    /// fileDrops is `HtmlOverlay.fileDrops`, left out when false; an older presenter ignores it and refuses file drops.
    public var fileDrops: Bool?
    /// esc is the page's `PageEscape`, left out for a page that keeps Esc; an older presenter ignores it.
    public var esc: String?
    /// ctrlTab is `HtmlOverlay.ctrlTab`, left out when false; an older presenter ignores it and keeps the key.
    public var ctrlTab: Bool?
    /// pageKeysFirst is `HtmlOverlay.pageKeysFirst`, left out when false; an older presenter ignores it.
    public var pageKeysFirst: Bool?

    public init(page: String, token: String, source: PresentationPageSource, identity: String, chromeless: Bool,
                javascript: Bool, navigation: Bool, browse: Bool, persistent: Bool, backgroundColor: String?,
                pane: PresentationPane?, sizePercent: Int?, points: OverlayPointSize = OverlayPointSize(),
                follow: Bool, markdownLinks: MarkdownLinkGrant? = nil, textLog: TextLog? = nil,
                textSeed: PresentationTextState? = nil, acceptFiles: Bool = false, fileDrops: Bool = false,
                esc: PageEscape? = nil, ctrlTab: Bool = false, pageKeysFirst: Bool = false) {
        self.esc = esc?.rawValue
        self.ctrlTab = ctrlTab ? true : nil
        self.pageKeysFirst = pageKeysFirst ? true : nil
        self.acceptFiles = acceptFiles ? true : nil
        self.fileDrops = fileDrops ? true : nil
        self.markdownLinks = markdownLinks
        self.textLog = textLog
        self.textSeed = textSeed
        self.page = page
        self.token = token
        self.source = source
        self.identity = identity
        self.chromeless = chromeless
        self.javascript = javascript
        self.navigation = navigation
        self.browse = browse
        self.persistent = persistent
        self.backgroundColor = backgroundColor
        self.pane = pane
        self.sizePercent = sizePercent
        width = points.width
        height = points.height
        self.follow = follow
    }

    public var points: OverlayPointSize {
        get { OverlayPointSize(width: width, height: height) }
        set {
            width = newValue.width
            height = newValue.height
        }
    }
}

/// PresentationPageChange names one handed-over page by the origin's id, with a reason when the presenter
/// refuses it or took it down because its channel ended.
public struct PresentationPageChange: Codable, Equatable, Sendable {
    /// channelLost is the reason of a page a presenter took down because its channel ended, not because anyone closed it.
    public static let channelLost = "channel-lost"

    public var page: String
    public var reason: String?
    public var offer: Int?

    public init(page: String, reason: String? = nil, offer: Int? = nil) {
        self.page = page
        self.reason = reason
        self.offer = offer
    }
}

/// PresentationPageAction is what the origin asks of a handed-over page. The text actions go only to a presenter
/// listing `page.text`, `files` only to one listing `page.files`, and `openFile` and `diff` only on a folder page: an
/// older one cannot decode them and would end the stream.
public enum PresentationPageAction: String, Codable, Sendable {
    case hide, show, reloadOriginal, reloadCurrent, back, forward, browser, resize
    case follow, search, wrap, expand, changes, files, openFile, diff

    /// answersWithResult says the presenter answers this action with a `pageResult` rather than only `appliedSeq`.
    public var answersWithResult: Bool {
        switch self {
        case .follow, .search, .wrap, .expand, .changes, .files, .openFile, .diff: return true
        case .hide, .show, .reloadOriginal, .reloadCurrent, .back, .forward, .browser, .resize: return false
        }
    }
}

/// PresentationTextStep is a one-shot move on a text page: a search step or close, or a diff change step.
public enum PresentationTextStep: String, Codable, Sendable {
    case next, prev, close
}

/// PresentationPageCommand is one origin request for a handed-over page. `seq` grows per page, and the
/// presenter echoes the last one it applied in `PresentationPageState.appliedSeq`.
public struct PresentationPageCommand: Codable, Equatable, Sendable {
    public var page: String
    public var seq: Int
    public var action: PresentationPageAction
    public var sizePercent: Int?
    public var width: Int?
    public var height: Int?
    /// merge asks a resize to keep the axes it does not name, for a picture the presenter sized itself; nil, and
    /// left out of the frame, for every other command, which replaces the size whole.
    public var merge: Bool?
    /// toggle is a follow or wrap request's mode.
    public var toggle: ControlToggleMode?
    /// query is a search request's new query; a search carries either it or a step.
    public var query: String?
    public var step: PresentationTextStep?
    /// file is a diff page file jump's target, a number from 1 or a path as the page shows it, or a folder page's new path.
    public var file: String?

    public init(page: String, seq: Int, action: PresentationPageAction, sizePercent: Int? = nil,
                points: OverlayPointSize = OverlayPointSize(), merge: Bool? = nil, toggle: ControlToggleMode? = nil,
                query: String? = nil, step: PresentationTextStep? = nil, file: String? = nil) {
        self.file = file
        self.page = page
        self.seq = seq
        self.action = action
        self.sizePercent = sizePercent
        width = points.width
        height = points.height
        self.merge = merge
        self.toggle = toggle
        self.query = query
        self.step = step
    }

    public var points: OverlayPointSize {
        get { OverlayPointSize(width: width, height: height) }
        set {
            width = newValue.width
            height = newValue.height
        }
    }
}

/// PresentationPageState is what a handed-over page shows on the presenter. `address` is the origin's logical
/// address, never the presenter's own scheme URL. Strings are bounded before sending, since the page writes
/// its title and a long one must not cost a frame.
public struct PresentationPageState: Codable, Equatable, Sendable {
    public static let maxTitle = 1024
    public static let maxAddress = 8192
    public static let maxError = 1024

    public var page: String
    public var title: String?
    public var address: String?
    public var load: HtmlLoadState
    public var error: String?
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var hidden: Bool
    public var appliedSeq: Int
    /// text is a text or markdown page's live state; an origin predating `page.text` ignores the key.
    public var text: PresentationTextState?
    /// folder is what a folder page shows, `text` then its shown file's state; nil until the page has read its folder.
    public var folder: FolderState?
    /// folderChange is what the user changed there since the last report.
    public var folderChange: FilePlaces.Change?
    public var offer: Int?

    public init(page: String, title: String?, address: String?, load: HtmlLoadState, error: String?,
                canGoBack: Bool, canGoForward: Bool, hidden: Bool, appliedSeq: Int, text: PresentationTextState? = nil,
                folder: FolderState? = nil, offer: Int? = nil) {
        self.folder = folder
        self.page = page
        self.title = title.map { String($0.prefix(Self.maxTitle)) }
        self.address = address.map { String($0.prefix(Self.maxAddress)) }
        self.load = load
        self.error = error.map { String($0.prefix(Self.maxError)) }
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.hidden = hidden
        self.appliedSeq = appliedSeq
        self.text = text
        self.offer = offer
    }
}

/// PresentationTextState is a text or markdown page's live state on the presenter: a log page's following and last
/// read, the search query under the presenter's revision with its counts, wrap, expand, a diff page's changes, and `files`.
public struct PresentationTextState: Codable, Equatable, Sendable {
    public var following: Bool?
    public var log: TextLogReport?
    public var query: String?
    public var revision: Int
    public var matches: Int?
    public var current: Int?
    public var wrap: Bool
    /// expand is true while a JSON Lines, CSV or TSV page is laid out; nil means off, and is all a presenter predating
    /// `page.expand` ever sends.
    public var expand: Bool?
    public var changes: TextChanges?
    /// files is a diff page's file or a markdown page's heading in view; an origin predating `page.files` ignores the key.
    public var files: TextFiles?

    public init(following: Bool? = nil, log: TextLogReport? = nil, query: String? = nil, revision: Int = 0,
                matches: Int? = nil, current: Int? = nil, wrap: Bool = false, changes: TextChanges? = nil,
                files: TextFiles? = nil, expand: Bool? = nil) {
        self.files = files.map { TextFiles(count: $0.count, current: $0.current, path: String($0.path.prefix(TextFiles.maxPath))) }
        self.following = following
        self.log = log
        self.query = query.map { String($0.prefix(TextSearch.maxQuery)) }
        self.revision = revision
        self.matches = matches
        self.current = current
        self.wrap = wrap
        self.expand = expand
        self.changes = changes
    }
}

/// PresentationPageResult answers one text action by its `seq`, with the page's text state after it, so the origin
/// replies with state its tree already shows.
public struct PresentationPageResult: Codable, Equatable, Sendable {
    public static let maxText = 1024
    /// deadline is how long the origin waits for a result before answering the caller without one.
    public static let deadline = Duration.seconds(5)
    /// folderDeadline is that for a folder page, where git may be at work.
    public static let folderDeadline = Duration.seconds(30)

    public var page: String
    public var seq: Int
    public var ok: Bool
    public var text: String?
    public var error: String?
    public var state: PresentationTextState?
    public var folder: FolderState?
    public var offer: Int?

    public init(page: String, seq: Int, ok: Bool, text: String? = nil, error: String? = nil,
                state: PresentationTextState? = nil, folder: FolderState? = nil, offer: Int? = nil) {
        self.folder = folder
        self.page = page
        self.seq = seq
        self.ok = ok
        self.text = text.map { String($0.prefix(Self.maxText)) }
        self.error = error.map { String($0.prefix(Self.maxText)) }
        self.state = state
        self.offer = offer
    }
}
