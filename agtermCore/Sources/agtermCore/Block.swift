import Foundation

/// Block is a pane's base content: a terminal, or a page with no terminal under it.
enum Block {
    case terminal(TerminalBlock)
    case page(PageBlock)
}

/// PageBlock is a page row's base content. Its page is nil while the row waits for one, as a row attached from another
/// host does.
struct PageBlock {
    /// placeholderIdentity is what the non-optional `Session.paneIdentity` answers for agterm-linux. It names no terminal,
    /// daemon or session, so nothing resolves it.
    let placeholderIdentity = UUID()
    var cwd: String
    var page: HtmlOverlay?
    var backgroundColor: String?
}
