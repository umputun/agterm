import Foundation

/// PresentationFolderOpen is a viewer's Files key in an attached pane, named by its daemon identity on the origin.
/// `sizePercent` is that viewer's own setting for a page's size.
public struct PresentationFolderOpen: Codable, Equatable, Sendable {
    public var pane: UUID
    public var sizePercent: Int?

    public init(pane: UUID, sizePercent: Int? = nil) {
        self.pane = pane
        self.sizePercent = sizePercent
    }
}

extension AppStore {
    /// folderOpenRequest is the frame that asks `session`'s origin for the folder its pane `pane` works in, under the
    /// rules of `linkClickRequest`.
    public func folderOpenRequest(_ session: UUID, pane: UUID?, sizePercent: Int?, originOpensFolders: Bool, hidden: Bool,
                                  originTakesLeads: Bool = false) -> Result<PresentationFolderOpen, RemoteLinkRefusal> {
        linkClickRequest(RemoteLinkClick(raw: "", session: session, pane: pane, mode: .overlay), originSupportsClick: originOpensFolders,
                         hidden: hidden, originTakesLeads: originTakesLeads)
            .map { PresentationFolderOpen(pane: $0.pane, sizePercent: sizePercent) }
            .mapError { $0 == .originTooOld ? .foldersUnsupported : $0 }
    }
}

#if !os(iOS)
extension ControlSessionOverlayOpenOptions {
    /// folder opens the page `start` names, for viewer `forwardedTo` when its Files key asked.
    public static func folder(_ start: FileTreeReader.Start, sizePercent: Int?, forwardedTo: Int? = nil) -> Self {
        var options = Self(command: "", cwd: nil, wait: false, sizePercent: sizePercent, backgroundColor: nil,
                           page: .files(root: start.root), forwardedTo: forwardedTo)
        options.openedFolder = start.folder
        return options
    }
}
#endif
