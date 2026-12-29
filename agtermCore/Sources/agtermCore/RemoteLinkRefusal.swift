import Foundation

/// RemoteLinkClick is a path clicked in a pane attached from another Mac. `pane` is this Mac's identity of the
/// clicked pane, not the other Mac's.
public struct RemoteLinkClick: Equatable, Sendable {
    public let raw: String
    public let session: UUID
    public let pane: UUID?
    public let mode: LinkOpenMode

    public init(raw: String, session: UUID, pane: UUID?, mode: LinkOpenMode) {
        self.raw = raw
        self.session = session
        self.pane = pane
        self.mode = mode
    }
}

/// RemoteLinkRefusal is why a path clicked in a pane attached from another Mac was not opened. It travels by its raw
/// value, and the presenting Mac builds the text itself, so no wording from the other Mac reaches the screen.
public enum RemoteLinkRefusal: String, Equatable, Sendable, CaseIterable {
    case revealIntent
    case notPresenter
    case originTooOld
    case paneNotAttached
    /// hidden: a HUD, a zoomed terminal or a cover on this Mac would hide the page.
    case hidden
    case notFound
    /// notAPage: the file exists on the other Mac but is not a kind a page can show.
    case notAPage
    /// notOpened: the other Mac could not open the page, for a busy slot or a pane led from there.
    case notOpened
    /// forwardFailed: the port forward a loopback link clicked here needs to its host did not come up. Never sent.
    case forwardFailed
    /// snapshotFailed: the file an `open` rule or a save was offered could not be copied here. Never sent.
    case snapshotFailed
    /// tooLarge: the file to save is over `LinkPolicy.saveBytes`.
    case tooLarge
    /// unreadable: the path to save names no regular file the other Mac can read.
    case unreadable
    /// saveUnsupported: the other Mac's agterm cannot send a file to save. Never sent.
    case saveUnsupported
    /// foldersUnsupported: the other Mac's agterm cannot show a folder here. Never sent.
    case foldersUnsupported
    /// folderNotOpened: the other Mac could not open the folder, for a busy slot or one it cannot read.
    case folderNotOpened
    /// folderTooBroad: the pane works in the other Mac's home folder or at its root.
    case folderTooBroad
    /// noAnswer: the other Mac did not answer a click asking to save in time. Never sent.
    case noAnswer
    /// connectionLost: the connection to the other Mac was down or dropped before the file to save was copied. Never sent.
    case connectionLost

    /// folder is the refusal for a folder that failed to open with `message`.
    public static func folder(_ message: String) -> RemoteLinkRefusal { message == OverlayHtmlError.folderTooBroad ? .folderTooBroad : .folderNotOpened }

    /// message is the refusal's text for a session attached from `host`.
    public func message(host: String) -> String {
        switch self {
        case .revealIntent: return "the file is on \(host); only a file on this Mac can be revealed in Finder"
        case .notPresenter: return "another Mac presents this session, so \(host) cannot show the file here"
        case .originTooOld: return "the agterm on \(host) is too old to open clicked files"
        case .paneNotAttached: return "this pane is not attached to \(host)"
        case .hidden: return "the page from \(host) would be hidden here"
        case .notFound: return "no such file on \(host)"
        case .notAPage: return "\(host) cannot show this file as a page"
        case .notOpened: return "\(host) could not open the file here"
        case .forwardFailed: return "the port forward to \(host) failed"
        case .snapshotFailed: return "the file from \(host) could not be copied here"
        case .tooLarge: return "the file on \(host) is over the \(LinkPolicy.saveBytes >> 20) MB limit"
        case .unreadable: return "\(host) cannot read this as a file"
        case .saveUnsupported: return "the agterm on \(host) is too old to send a file to save"
        case .foldersUnsupported: return "the agterm on \(host) is too old to show its folders here"
        case .folderNotOpened: return "\(host) could not open the folder here"
        case .folderTooBroad: return "the pane is in the home folder of \(host) or at its root, which Files does not open"
        case .noAnswer: return "\(host) did not answer"
        case .connectionLost: return "the connection to \(host) is down"
        }
    }
}
