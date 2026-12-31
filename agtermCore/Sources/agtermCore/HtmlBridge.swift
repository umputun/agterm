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
    /// showsSelection is false on a phone, whose user cannot see what is current on the Mac, so a command there must
    /// name the session, workspace or closed session it acts on.
    let showsSelection: Bool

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
    static let unnamedSession = HtmlBridgeError(
        message: "On the phone, a panel's session command must name a session by its id: the one selected on the Mac is not shown here")
    static let unnamedWorkspace = HtmlBridgeError(
        message: "On the phone, a panel's command must name a workspace by its id: the current one on the Mac is not shown here")
    static let unnamedClosed = HtmlBridgeError(
        message: "On the phone, a panel must name what to reopen by its Recent Closed id: the last one closed on the Mac is not shown here")
    static let unnamedSurface = HtmlBridgeError(
        message: "On the phone, a panel's surface command must name a surface by its id from tree: the active one on the Mac is not shown here")
    static let unnamedWindow = HtmlBridgeError(
        message: "On the phone, a panel's command must name a window where it reads one, window.* as the target and most others as window: the frontmost one on the Mac is not shown here")
    static let relativeStep = HtmlBridgeError(
        message: "On the phone, a panel cannot step to another session or workspace: the current one on the Mac is not shown here")
    /// phoneMessages are the refusals only a phone's panel gets, which the phone matches to show the reason over the page.
    public static let phoneMessages = Set([unnamedSession, unnamedSurface, unnamedWorkspace, unnamedWindow, unnamedClosed,
                                                 relativeStep].map(\.message))
}

/// HtmlBridge turns a page's message into the socket's request, so a page speaks the wire protocol and nothing
/// else. Missing targets and windows use the page's context where the command permits defaults.
/// Explicit addresses resolve as they would over the socket.
public enum HtmlBridge {
    // streams and post-reply work need more than one request and reply; the page read would let a file page shown
    // on another Mac read a page rendered here with this Mac's logins; insert would let a page type into another editor
    // a page call would let one page run another page's code
    // action.run acts on the Mac's current selection even when the page belongs to another session
    private static let refused: Set<Command> = [.actionRun, .zmxPresent, .catalogSubscribe, .sessionOverlayJobRun, .sessionOverlayPageServe, .zmxReset,
                                                .sessionCompanionPageAttach, .sidebarPanelAttach, .sessionOverlayPage, .sessionOverlayCall, .insert, .insertSubmit,
                                                .reviewOpen, .reviewShow, .reviewNote, .reviewAnswer, .reviewSubmit, .reviewCancel, .reviewResult,
                                                .reviewMove, .reviewLater]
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
                                                   .sessionOverlayFiles, .sessionOverlayOpenFile, .sessionOverlayDiff, .sessionOverlayWrap,
                                                   .sessionOverlayExpand]
    // these read `args.targets` in place of `target`
    private static let batched: Set<Command> = [.sessionClose, .sessionTerminate, .sessionMove, .sessionDetach]
    // these take their window only as `args.window`
    private static let windowScoped: Set<Command> = [.sidebarPanelOpen, .sidebarPanelClose, .sidebarPanelReload, .sidebarPanelCollapse,
                                                     .sidebarPanelExpand, .sidebarPanelHeight, .sidebarExpand, .sidebarCollapse, .sidebarWidth, .sidebarMode,
                                                     .workspaceNew, .workspaceFilter, .sessionNew, .sessionRemoteNew, .tree]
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
                if !panel.showsSelection, let refusal = phoneRefusal(request) { return .failure(refusal) }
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

    /// reviewRefusal answers a page's request that would close a review, nil for any other. `holdsReview` resolves the
    /// slot as the command would.
    public static func reviewRefusal(_ request: ControlRequest,
                                     holdsReview: (_ target: String?, _ window: String?, _ pane: OverlayPane?) -> Bool) -> ControlResponse? {
        guard [.sessionOverlayClose, .sessionOverlaySubmit].contains(request.cmd),
              holdsReview(request.target, request.args?.window, request.args?.pane.flatMap(OverlayPane.init(controlName:))) else { return nil }
        return ControlResponse(ok: false, error: "\(request.cmd.rawValue): a page cannot end a review")
    }

    private static func decode(_ data: Data) -> Result<ControlRequest, HtmlBridgeError> {
        let decoded: ControlRequest
        do {
            decoded = try JSONDecoder().decode(ControlRequest.self, from: data)
        } catch {
            return .failure(HtmlBridgeError(message: ControlWire.invalidRequestMessage(error)))
        }
        guard !refused.contains(decoded.cmd) else { return .failure(.unsupported(decoded.cmd.rawValue)) }
        // listing a repository runs git, which can run a program the repository names
        guard decoded.args?.folder == nil, decoded.args?.review?.open?.kind != .folder else { return .failure(HtmlBridgeError(message: "a page cannot open a folder")) }
        return .success(decoded)
    }

    /// phoneRefusal is why `request` would act on what is current on the Mac, which the phone does not show; nil when it
    /// names everything it acts on.
    private static func phoneRefusal(_ request: ControlRequest) -> HtmlBridgeError? {
        if misplacesWindow(request) { return .unnamedWindow }
        switch request.cmd {
        // both ignore any target
        case .sessionGo, .workspaceGo: return .relativeStep
        case .recentOpen: return request.target.map(isNamed) == true ? nil : .unnamedClosed
        case .workspaceFilter: return nil
        case .workspaceNew: return [request.args?.after, request.args?.before].allSatisfy { $0.map(isNamed) != false } ? nil : .unnamedWorkspace
        case .sessionMove, .sessionCompanionPromote:
            if let workspace = request.args?.workspace, !isNamed(workspace) { return .unnamedWorkspace }
        case .msgSend:
            // one with no address goes to the panel's own window, so `root` is that window's
            if let workspace = request.args?.workspace,
               !(addressed(request) ? namesWorkspace(workspace, window: request.args?.window) : isNamed(workspace)) { return .unnamedWorkspace }
        default:
            if request.cmd.rawValue.hasPrefix("workspace.") {
                return request.target.map { namesWorkspace($0, window: request.args?.window) } == true ? nil : .unnamedWorkspace
            }
        }
        if namesSessions(request) { return nil }
        // a cursor read by pane id takes a session
        let takesSurface = request.cmd == .surfaceZoom || (request.cmd == .surfaceCursor && (request.args?.paneID ?? "").isEmpty)
        return takesSurface ? .unnamedSurface : .unnamedSession
    }

    /// misplacesWindow is whether `request` carries an address but no window in the field its command reads, so the
    /// command would take the frontmost one; an unaddressed request keeps its default.
    private static func misplacesWindow(_ request: ControlRequest) -> Bool {
        guard addressed(request) else { return false }
        // they read no window at all
        if [.sidebar, .windowGo].contains(request.cmd) { return true }
        if request.cmd.takesWindowTarget {
            return request.target?.trimmedOrNil == nil
        }
        if let window = request.args?.window { return window.trimmedOrNil == nil }
        // without a session these open over a window
        let opensOverWindow = request.target == nil && (request.cmd == .pickOpen || (request.cmd == .askOpen && request.args?.style == "gui"))
        return windowScoped.contains(request.cmd) || opensOverWindow
    }

    // `root` with no window is the frontmost window's
    private static func namesWorkspace(_ workspace: String, window: String?) -> Bool {
        isNamed(workspace) && (workspace != ControlWorkspaceNode.rootTarget || window.map(isNamed) == true)
    }

    // some commands read a blank as `active`; a message or dashboard address carries its pane after a colon
    private static func isNamed(_ address: String) -> Bool {
        let head = address.prefix { $0 != ":" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return !head.isEmpty && head.lowercased() != "active"
    }

    /// namesSessions is whether nothing in `request` falls to the selected session, wherever a session goes; `targets`
    /// stands in for `target` only for a command that reads it.
    private static func namesSessions(_ request: ControlRequest) -> Bool {
        // `active` is a window here
        if request.cmd.rawValue.hasPrefix("window.") || clearsFlags(request) { return true }
        let args = request.args ?? ControlArgs(), targets = args.targets ?? []
        // a surface command names no session either and lands on the selected one's pane
        if isSessionTargeted(request.cmd, args: args) || [.surfaceZoom, .surfaceCursor].contains(request.cmd) {
            guard request.target != nil || (batched.contains(request.cmd) && !targets.isEmpty) else { return false }
        }
        let named = targets + (args.recipients ?? []) + (args.sessions ?? [])
            + [request.target, args.session, args.parent, args.after, args.before, args.identity].compactMap { $0 }
        return named.allSatisfy(isNamed)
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
            } else if request.cmd.takesWindowTarget, request.cmd != .windowRemoteDismiss, request.cmd != .windowRemoteReconnect {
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
