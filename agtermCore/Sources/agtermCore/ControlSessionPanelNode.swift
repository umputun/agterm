/// ControlSessionPanelNode is the session shown in another one's overlay slot.
public struct ControlSessionPanelNode: Codable, Sendable, Equatable {
    public struct Pane: Codable, Sendable, Equatable {
        /// pane is the pane's place in the panel, `left` for the first pane on either axis.
        public let pane: String
        /// id is what `session.lead --pane-id` takes, never the shown pane's own id.
        public let id: String
        /// lead is omitted until the pane's terminal reports it.
        public let lead: ZmxLeadRole?
    }

    public let session: String
    public let panes: [Pane]
    public let focused: String
    public let axis: String
    public let ratio: Double
    /// titleBar is omitted for a panel without the bar.
    public let titleBar: Bool?

    @MainActor
    init(_ panel: SessionPanel) {
        session = panel.session.uuidString
        panes = zip(OverlayPane.allCases, panel.panes).map { side, pane in
            Pane(pane: side.rawValue, id: pane.id.uuidString, lead: ZmxLeadBook.shared.role(pane: pane.id))
        }
        focused = (panel.secondFocused ? OverlayPane.right : .left).rawValue
        axis = panel.axis.rawValue
        ratio = panel.ratio
        titleBar = panel.titleBar ? true : nil
    }
}
