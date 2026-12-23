import Foundation

extension ControlWire {
    /// invalidRequestMessage is the error for a request that does not decode, shared by the socket and the page
    /// bridge. It reports the `DecodingError`'s context, which names the rejected `cmd`; `localizedDescription`
    /// does not, and `DecodingError.debugDescription` is newer than the deployment target.
    public static func invalidRequestMessage(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return "invalid request: \(error.localizedDescription)" }
        switch decoding {
        case .dataCorrupted(let context), .keyNotFound(_, let context),
             .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "invalid request: \(context.debugDescription)"
        @unknown default:
            return "invalid request: \(String(describing: decoding))"
        }
    }
}

/// HtmlBridgePage is where a requesting page sits when its request arrives: the window, the session and the
/// pane slot (nil for the session-wide one) holding it.
public struct HtmlBridgePage: Sendable, Equatable {
    public let window: String?
    public let session: UUID
    public let pane: OverlayPane?

    public init(window: String?, session: UUID, pane: OverlayPane?) {
        self.window = window
        self.session = session
        self.pane = pane
    }
}

/// HtmlBridgePanel is where a sidebar panel page sits when its request arrives: its window and that window's selected
/// session, nil with none. A panel has no slot of its own, so session defaults follow the selection at request time.
public struct HtmlBridgePanel: Sendable, Equatable {
    public let window: String?
    public let session: UUID?
    /// showsSelection is false on a phone, whose user cannot see the selected session, so a session command there must
    /// name its own.
    public let showsSelection: Bool

    public init(window: String?, session: UUID?, showsSelection: Bool = true) {
        self.window = window
        self.session = session
        self.showsSelection = showsSelection
    }
}

/// HtmlBridgeError is why a page's message was not turned into a request.
public struct HtmlBridgeError: Error, Equatable, Sendable {
    public let message: String

    static func unsupported(_ cmd: String) -> HtmlBridgeError {
        HtmlBridgeError(message: "\(cmd) cannot be sent from a page")
    }

    static let noSelectedSession = HtmlBridgeError(message: "no selected session in this window")
    static let noOverlaySlot = HtmlBridgeError(message: "a sidebar panel has no overlay slot")
    /// unnamedSession also reaches the phone, which matches it to show the reason over the panel.
    public static let unnamedSession = HtmlBridgeError(
        message: "On the phone, a panel's session command must name a session by its id: the one selected on the Mac is not shown here")
}

/// HtmlBridge turns a page's message into the socket's request, so a page speaks the wire protocol and nothing
/// else. Missing targets and windows use the page's context where the command permits defaults.
/// Explicit addresses resolve as they would over the socket.
public enum HtmlBridge {
    // streams and post-reply work need more than one request and reply; the page read would let a file page shown
    // on another Mac read a page rendered here with this Mac's logins; insert would let a page type into another editor
    private static let refused: Set<Command> = [.zmxPresent, .catalogSubscribe, .sessionOverlayJobRun, .sessionOverlayPageServe, .zmxReset,
                                                .sessionCompanionPageAttach, .sidebarPanelAttach, .sessionOverlayPage, .insert]
    // commands that cannot default to the page's session
    private static let notSessionTargeted: Set<Command> = [.sessionNew, .sessionRemoteNew, .sessionGo, .sessionUndo, .sessionCloseChecked, .sessionOverlayJobRun,
                                                                  .sessionOverlayPageServe]
    // session commands outside the `session.` names; `ask.open` joins them unless it asks in the window's GUI
    private static let sessionTargeted: Set<Command> = [.notify, .fontInc, .fontDec, .fontReset, .keymapRun, .keymapRunPane]
    // resize included: a pane page's own request then meets the pane refusal instead of resizing the session's
    private static let ownOverlay: Set<Command> = [.sessionOverlayClose, .sessionOverlayReload, .sessionOverlayResize,
                                                   .sessionOverlayNavigate, .sessionOverlaySubmit,
                                                   .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle,
                                                   .sessionOverlayFollow, .sessionOverlaySearch, .sessionOverlayChanges,
                                                   .sessionOverlayFiles, .sessionOverlayWrap, .sessionOverlayExpand]
    // these read `args.targets` in place of `target`
    private static let batched: Set<Command> = [.sessionClose, .sessionTerminate, .sessionMove, .sessionDetach]
    // these take their window as `target`, not as `args.window`
    private static let windowTargeted: Set<Command> = [.windowClose, .windowSelect, .windowRename, .windowDelete,
                                                       .windowResize, .windowMove, .windowZoom, .windowFullscreen,
                                                       .windowMinimize]
    // app-global commands that refuse any window
    private static let windowless: Set<Command> = [.hooksReload, .hooksList, .remoteList, .browserClear, .browserLinks,
                                                   .recentList, .recentClear, .updateCheck]
    // they act on the frontmost window unless the page names one, so a page keeps driving the window in front
    private static let frontmost: Set<Command> = [.sidebarMode]
    // a target names no window for these (a remote session, dashboard cells, or nothing the command reads), so they still
    // land in the page's window
    private static let placedLocally: Set<Command> = [.zmxAttach, .zmxAttachGroup, .dashboard, .recentOpen,
                                                      .sidebarProjectionSet, .sidebarProjectionShow,
                                                      .sidebarProjectionDelete]

    public static func request(from data: Data, page: HtmlBridgePage) -> Result<ControlRequest, HtmlBridgeError> {
        decode(data).flatMap { withDefaults($0, window: page.window, session: page.session, pane: page.pane) }
    }

    /// request(from:panel:) builds a sidebar panel page's request: its own close and reload act on the panel, its other
    /// own-overlay commands have no slot, and a session default with no selected session is refused, never sent to
    /// another window.
    public static func request(from data: Data, panel: HtmlBridgePanel) -> Result<ControlRequest, HtmlBridgeError> {
        decode(data).flatMap { request in
            guard ownOverlay.contains(request.cmd), !addressed(request) else {
                guard panel.showsSelection || namesSessions(request) else { return .failure(.unnamedSession) }
                return withDefaults(request, window: panel.window, session: panel.session, pane: nil)
            }
            let args = ControlArgs(window: panel.window)
            switch request.cmd {
            case .sessionOverlayClose: return .success(ControlRequest(cmd: .sidebarPanelClose, args: args))
            case .sessionOverlayReload: return .success(ControlRequest(cmd: .sidebarPanelReload, args: args))
            default: return .failure(.noOverlaySlot)
            }
        }
    }

    private static func decode(_ data: Data) -> Result<ControlRequest, HtmlBridgeError> {
        let decoded: ControlRequest
        do {
            decoded = try JSONDecoder().decode(ControlRequest.self, from: data)
        } catch {
            return .failure(HtmlBridgeError(message: ControlWire.invalidRequestMessage(error)))
        }
        guard !refused.contains(decoded.cmd) else { return .failure(.unsupported(decoded.cmd.rawValue)) }
        return .success(decoded)
    }

    /// namesSessions is whether nothing in `request` falls to the selected session: `active` and a blank, which some
    /// commands read as `active`, are refused wherever a session goes, and `targets` stands in for `target` only for a command that reads it.
    private static func namesSessions(_ request: ControlRequest) -> Bool {
        // `active` is a window or a workspace here
        if ["window.", "workspace."].contains(where: request.cmd.rawValue.hasPrefix) || clearsFlags(request) { return true }
        let args = request.args ?? ControlArgs(), targets = args.targets ?? []
        // a surface command names no session either and lands on the selected one's pane
        if isSessionTargeted(request.cmd, args: args) || [.surfaceZoom, .surfaceCursor].contains(request.cmd) {
            guard request.target != nil || (batched.contains(request.cmd) && !targets.isEmpty) else { return false }
        }
        let named = targets + (args.recipients ?? []) + (args.sessions ?? [])
            + [request.target, args.parent, args.after, args.before, args.identity].compactMap { $0 }
        // a message or dashboard address carries its pane after a colon
        return named.allSatisfy {
            let head = $0.prefix { $0 != ":" }.trimmingCharacters(in: .whitespacesAndNewlines)
            return !head.isEmpty && head.lowercased() != "active"
        }
    }

    private static func addressed(_ request: ControlRequest) -> Bool {
        request.target != nil || request.args?.targets != nil || request.args?.window != nil
    }

    private static func withDefaults(_ request: ControlRequest, window: String?, session: UUID?,
                                     pane: OverlayPane?) -> Result<ControlRequest, HtmlBridgeError> {
        var request = request
        var args = request.args ?? ControlArgs()
        if request.cmd == .sessionOverlayReload, args.current == nil { args.current = true }
        if placedLocally.contains(request.cmd) || clearsFlags(request) {
            if args.window == nil { args.window = window }
        } else if !addressed(request), !windowless.contains(request.cmd), !frontmost.contains(request.cmd), !opensInEveryWindow(request) {
            if isSessionTargeted(request.cmd, args: args) {
                guard let session else { return .failure(.noSelectedSession) }
                request.target = session.uuidString
                if ownOverlay.contains(request.cmd), args.pane == nil { args.pane = pane?.rawValue }
            } else if windowTargeted.contains(request.cmd) {
                request.target = window
            } else {
                args.window = window
            }
        }
        request.args = args == ControlArgs() ? nil : args
        return .success(request)
    }

    // clear unflags every row of the window it resolves and ignores any target, so it takes the page's window
    private static func clearsFlags(_ request: ControlRequest) -> Bool {
        request.cmd == .sessionFlag && request.args?.mode == "clear"
    }

    // an explicit window still reaches the dispatcher, which refuses it beside allWindows
    private static func opensInEveryWindow(_ request: ControlRequest) -> Bool {
        request.cmd == .sidebarPanelOpen && request.args?.allWindows == true
    }

    private static func isSessionTargeted(_ cmd: Command, args: ControlArgs) -> Bool {
        if cmd == .askOpen || cmd == .askAgent { return args.style != "gui" }
        // a page's own result is read by the page's id, its session closed or not
        if cmd == .sessionOverlayResult, args.page != nil { return false }
        return (cmd.rawValue.hasPrefix("session.") && !notSessionTargeted.contains(cmd)) || sessionTargeted.contains(cmd)
    }
}
