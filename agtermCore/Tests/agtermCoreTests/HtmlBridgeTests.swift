import Foundation
import Testing
@testable import agtermCore

struct HtmlBridgeTests {
    let session = UUID()
    let page: HtmlBridgePage

    init() {
        page = HtmlBridgePage(window: "W1", session: session, pane: .right)
    }

    private func build(_ json: String, from origin: HtmlBridgePage? = nil) -> Result<ControlRequest, HtmlBridgeError> {
        HtmlBridge.request(from: Data(json.utf8), page: origin ?? page)
    }

    @Test func checkedCloseDoesNotDefaultToThePagesSession() throws {
        let built = try request(#"{"cmd":"session.close.checked","args":{"expectCompanions":[]}}"#)
        #expect(built.target == nil)
    }

    private func request(_ json: String) throws -> ControlRequest {
        try build(json).get()
    }

    @Test func anUntargetedSessionCommandActsOnThePagesOwnSession() throws {
        for json in [#"{"cmd":"session.rename","args":{"name":"build"}}"#, #"{"cmd":"session.status","args":{"status":"completed"}}"#] {
            let built = try request(json)
            #expect(built.target == session.uuidString)
            #expect(built.args?.window == nil)
        }
    }

    @Test(arguments: ["window.close", "window.select", "window.rename", "window.delete", "window.resize", "window.move",
                      "window.zoom", "window.fullscreen", "window.minimize"])
    func anUntargetedWindowCommandActsOnThePagesWindow(_ cmd: String) throws {
        let built = try request(#"{"cmd":"\#(cmd)"}"#)
        #expect(built.target == "W1")
        #expect(try request(#"{"cmd":"\#(cmd)","target":"W2"}"#).target == "W2")
    }

    @Test(arguments: Command.allCases.map(\.rawValue).filter { $0.hasPrefix("review.") })
    func aPageRunsNoReviewCommand(_ cmd: String) {
        #expect(throws: HtmlBridgeError.self) { try build(#"{"cmd":"\#(cmd)"}"#).get() }
    }

    // a name-only keymap.run from a background page ran against the window's selected session
    @Test func anUntargetedKeymapRunActsOnThePagesSession() throws {
        let built = try request(#"{"cmd":"keymap.run","args":{"name":"Deploy"}}"#)
        #expect(built.target == session.uuidString)
        #expect(built.args?.window == nil)

        let explicit = try request(#"{"cmd":"keymap.run","target":"other","args":{"name":"Deploy"}}"#)
        #expect(explicit.target == "other")
    }

    @Test func thePaneIsFilledOnlyForThePagesOwnOverlayCommands() throws {
        for cmd in ["session.overlay.close", "session.overlay.reload", "session.overlay.navigate", "session.overlay.submit",
                    "session.overlay.hide", "session.overlay.show", "session.overlay.toggle", "session.overlay.resize",
                    "session.overlay.follow", "session.overlay.search", "session.overlay.changes", "session.overlay.wrap",
                    "session.overlay.expand"] {
            let built = try request(#"{"cmd":"\#(cmd)"}"#)
            #expect(built.target == session.uuidString, "\(cmd)")
            #expect(built.args?.pane == "right", "\(cmd)")
        }
        let rename = try request(#"{"cmd":"session.rename","args":{"name":"x"}}"#)
        #expect(rename.args?.pane == nil)
        let targeted = try request(#"{"cmd":"session.overlay.close","target":"9C41"}"#)
        #expect(targeted.args?.pane == nil)
        let sessionWide = try build(#"{"cmd":"session.overlay.close"}"#,
                                    from: HtmlBridgePage(window: "W1", session: session, pane: nil)).get()
        #expect(sessionWide.args?.pane == nil)
    }

    @Test(arguments: ["zmx.present", "catalog.subscribe", "session.overlay.job.run", "session.overlay.page.serve", "zmx.reset",
                      "session.overlay.page", "session.overlay.call", "insert", "insert.submit"])
    func refusedCommandsNeverReachDispatch(_ cmd: String) {
        guard case .failure(let error) = build(#"{"cmd":"\#(cmd)"}"#) else { Issue.record("\(cmd) must be refused"); return }
        #expect(error.message == HtmlBridgeError.unsupported(cmd).message)
    }

    private func panelRequest(_ json: String, selected: UUID?) -> Result<ControlRequest, HtmlBridgeError> {
        HtmlBridge.request(from: Data(json.utf8), panel: HtmlBridgePanel(window: "W1", session: selected))
    }

    @Test func pagesAndPanelsCannotRunActions() {
        let json = #"{"cmd":"action.run","args":{"name":"toggle_sidebar"}}"#
        let refusal = HtmlBridgeError.unsupported("action.run")
        #expect(build(json) == .failure(refusal))
        #expect(panelRequest(json, selected: session) == .failure(refusal))
        let phone = HtmlBridgePanel(window: "W1", session: nil, showsSelection: false)
        #expect(HtmlBridge.request(from: Data(json.utf8), panel: phone) == .failure(refusal))
    }

    @Test func aPanelPageDefaultsToItsWindowsSelectedSessionAndNeverAnother() throws {
        let built = try panelRequest(#"{"cmd":"session.rename","args":{"name":"x"}}"#, selected: session).get()
        #expect(built.target == session.uuidString)
        #expect(built.args?.window == nil)
        #expect(try panelRequest(#"{"cmd":"session.rename","target":"other","args":{"name":"x"}}"#, selected: nil).get().target == "other")
        guard case .failure(let error) = panelRequest(#"{"cmd":"session.rename","args":{"name":"x"}}"#, selected: nil) else {
            Issue.record("a panel with no selected session must refuse a session default"); return
        }
        #expect(error == .noSelectedSession)
    }

    @Test func aPanelOnThePhoneNeverReachesTheSessionSelectedOnTheMac() throws {
        let phone = { (json: String) in
            HtmlBridge.request(from: Data(json.utf8), panel: HtmlBridgePanel(window: "W1", session: nil, showsSelection: false))
        }
        for json in [#"{"cmd":"session.close"}"#, #"{"cmd":"session.close","args":{"window":"W1"}}"#,
                     #"{"cmd":"session.close","target":"active"}"#, #"{"cmd":"session.close","args":{"targets":["9C41","active"]}}"#,
                     #"{"cmd":"session.type","args":{"text":"x","targets":["9C41"]}}"#,
                     #"{"cmd":"session.overlay.close","args":{"window":"W1"}}"#, #"{"cmd":"surface.cursor","args":{"paneID":"left"}}"#,
                     #"{"cmd":"session.close","args":{"targets":["9C41",""]}}"#,
                     #"{"cmd":"pick.open","target":"active"}"#, #"{"cmd":"session.new","args":{"after":"active"}}"#,
                     #"{"cmd":"msg.send","args":{"body":"x","recipients":["active:left"]}}"#,
                     #"{"cmd":"session.companion.move","target":"9C41","args":{"parent":"active"}}"#,
                     #"{"cmd":"session.overlay.open","target":"9C41","args":{"session":"active"}}"#] {
            guard case .failure(.unnamedSession) = phone(json) else { Issue.record("must be refused: \(json)"); continue }
        }
        for json in [#"{"cmd":"surface.zoom"}"#, #"{"cmd":"surface.zoom","target":""}"#, #"{"cmd":"surface.cursor","target":" "}"#] {
            guard case .failure(.unnamedSurface) = phone(json) else { Issue.record("must be refused: \(json)"); continue }
        }
        for json in ["delete", "detach", "rename", "move", "tint", "flag", "focus", "collapse", "expand", "select"].map({ #"{"cmd":"workspace.\#($0)"}"# })
            + [#"{"cmd":"workspace.delete","args":{"window":"W1"}}"#, #"{"cmd":"workspace.delete","args":{"targets":["9C41"]}}"#,
               #"{"cmd":"workspace.delete","target":" "}"#, #"{"cmd":"workspace.delete","target":"active","args":{"window":"W1"}}"#,
               #"{"cmd":"workspace.flag","target":"root"}"#, #"{"cmd":"session.move","target":"9C41","args":{"workspace":"active"}}"#,
               #"{"cmd":"session.companion.promote","target":"9C41","args":{"workspace":"active"}}"#,
               #"{"cmd":"workspace.new","args":{"after":"active"}}"#,
               #"{"cmd":"msg.send","args":{"body":"x","all":true,"workspace":"active"}}"#,
               #"{"cmd":"msg.send","target":"9C41","args":{"body":"x","all":true,"workspace":"root"}}"#] {
            guard case .failure(.unnamedWorkspace) = phone(json) else { Issue.record("must be refused: \(json)"); continue }
        }
        for json in [#"{"cmd":"session.go","target":"9C41","args":{"to":"next"}}"#, #"{"cmd":"workspace.go","target":"9C41","args":{"to":"next"}}"#] {
            guard case .failure(.relativeStep) = phone(json) else { Issue.record("must be refused: \(json)"); continue }
        }
        for json in [#"{"cmd":"recent.open"}"#, #"{"cmd":"recent.open","target":"","args":{"window":"W1"}}"#] {
            guard case .failure(.unnamedClosed) = phone(json) else { Issue.record("must be refused: \(json)"); continue }
        }
        for json in [#"{"cmd":"session.type","target":"9C41","args":{"text":"x"}}"#, #"{"cmd":"session.close","args":{"targets":["9C41"]}}"#,
                     #"{"cmd":"window.select","target":"active"}"#, #"{"cmd":"session.overlay.close"}"#, #"{"cmd":"pick.open"}"#,
                     #"{"cmd":"session.overlay.result","args":{"page":"9C41"}}"#, #"{"cmd":"workspace.delete","target":"9C41"}"#,
                     #"{"cmd":"workspace.flag","target":"root","args":{"window":"W1"}}"#, #"{"cmd":"workspace.new"}"#,
                     #"{"cmd":"workspace.filter"}"#, #"{"cmd":"recent.open","target":"9C41"}"#,
                     #"{"cmd":"session.move","target":"9C41","args":{"workspace":"root"}}"#] {
            #expect(throws: Never.self) { try phone(json).get() }
        }
        #expect(try phone(#"{"cmd":"msg.send","args":{"body":"x","all":true,"workspace":"root"}}"#).get().args?.window == "W1")
    }

    // window.delete with its window in `args.window` deleted the frontmost window instead
    @Test func aPanelOnThePhoneNeverReachesTheFrontmostWindowThroughAMisplacedAddress() throws {
        let build = { (json: String, phone: Bool) in
            HtmlBridge.request(from: Data(json.utf8), panel: HtmlBridgePanel(window: "W1", session: nil, showsSelection: !phone))
        }
        for json in [#"{"cmd":"window.delete","args":{"window":"W2"}}"#, #"{"cmd":"window.close","args":{"targets":["W2"]}}"#,
                     #"{"cmd":"sidebar.panel.close","target":"W2"}"#, #"{"cmd":"sidebar.panel.reload","args":{"window":" "}}"#,
                     #"{"cmd":"session.new","target":"W2"}"#, #"{"cmd":"recent.open","target":"9C41","args":{"window":""}}"#,
                     #"{"cmd":"window.close","target":" "}"#, #"{"cmd":"window.remote.dismiss","args":{"window":"W2"}}"#,
                     #"{"cmd":"window.remote.reconnect","target":""}"#, #"{"cmd":"tree","target":"W2"}"#,
                     #"{"cmd":"window.go","target":"W2","args":{"to":"next"}}"#,
                     #"{"cmd":"sidebar.mode","target":"W2","args":{"mode":"flagged"}}"#, #"{"cmd":"sidebar","args":{"mode":"hide","window":"W2"}}"#,
                     #"{"cmd":"recent.clear","args":{"window":" "}}"#, #"{"cmd":"pick.open","args":{"window":""}}"#,
                     #"{"cmd":"pick.open","args":{"targets":["W2"]}}"#, #"{"cmd":"ask.open","args":{"style":"gui","targets":["W2"]}}"#] {
            guard case .failure(.unnamedWindow) = build(json, true) else { Issue.record("must be refused: \(json)"); continue }
            #expect(throws: Never.self) { try build(json, false).get() }
        }
        for json in [#"{"cmd":"window.remote.dismiss"}"#, #"{"cmd":"window.remote.reconnect","target":"W2"}"#, #"{"cmd":"recent.clear"}"#,
                     #"{"cmd":"sidebar"}"#, #"{"cmd":"window.go","args":{"to":"next"}}"#, #"{"cmd":"sidebar.mode","args":{"mode":"tree"}}"#, #"{"cmd":"sidebar.mode","args":{"window":"W2"}}"#,
                     #"{"cmd":"pick.open","target":"9C41"}"#, #"{"cmd":"ask.open","args":{"style":"gui","window":"W2"}}"#,
                     #"{"cmd":"pick.result","target":"9C41"}"#, #"{"cmd":"window.select","target":"active"}"#] {
            #expect(throws: Never.self) { try build(json, true).get() }
        }
        #expect(try build(#"{"cmd":"window.delete"}"#, true).get().target == "W1")
        #expect(try build(#"{"cmd":"window.delete","target":"W2"}"#, true).get().target == "W2")
        #expect(try build(#"{"cmd":"sidebar.panel.close"}"#, true).get().args?.window == "W1")
        #expect(try build(#"{"cmd":"sidebar.panel.close","args":{"window":"W2"}}"#, true).get().args?.window == "W2")
    }

    @Test func aPanelPagesOwnCloseAndReloadActOnThePanelAndItsOtherOverlayCommandsAreRefused() throws {
        let close = try panelRequest(#"{"cmd":"session.overlay.close"}"#, selected: session).get()
        #expect(close == ControlRequest(cmd: .sidebarPanelClose, args: ControlArgs(window: "W1")))
        let reload = try panelRequest(#"{"cmd":"session.overlay.reload"}"#, selected: session).get()
        #expect(reload == ControlRequest(cmd: .sidebarPanelReload, args: ControlArgs(window: "W1")))
        guard case .failure(let error) = panelRequest(#"{"cmd":"session.overlay.hide"}"#, selected: session) else {
            Issue.record("a panel page's hide must be refused"); return
        }
        #expect(error == .noOverlaySlot)
        #expect(try panelRequest(#"{"cmd":"session.overlay.close","target":"9C41"}"#, selected: session).get().cmd == .sessionOverlayClose)
    }

    // a page's flag clear, targeted or not, cleared the frontmost window's flags instead of its own window's
    @Test func aPagesFlagClearActsOnItsOwnWindow() throws {
        for json in [#"{"cmd":"session.flag","args":{"mode":"clear"}}"#, #"{"cmd":"session.flag","target":"9C41","args":{"mode":"clear"}}"#] {
            #expect(try request(json).args?.window == "W1")
            #expect(try panelRequest(json, selected: nil).get().args?.window == "W1")
        }
        let named = try request(#"{"cmd":"session.flag","args":{"mode":"clear","window":"W2"}}"#)
        #expect(named.args?.window == "W2")
    }

    @Test func anAllWindowsPanelOpenGetsNoAutomaticWindow() throws {
        let open = try request(#"{"cmd":"sidebar.panel.open","args":{"html":"/p.html","allWindows":true}}"#)
        #expect(open.args?.window == nil)
        let named = try request(#"{"cmd":"sidebar.panel.open","args":{"html":"/p.html","allWindows":true,"window":"W2"}}"#)
        #expect(named.args?.window == "W2")
        #expect(try request(#"{"cmd":"tree","args":{"allWindows":true}}"#).args?.window == "W1")
    }

    @Test func aPagesSidebarModeStaysOnTheFrontmostWindowWhileItsProjectionsTakeItsOwn() throws {
        #expect(try request(#"{"cmd":"sidebar.mode","args":{"mode":"toggle"}}"#).args?.window == nil)
        #expect(try request(#"{"cmd":"sidebar.mode","args":{"mode":"tree","window":"W2"}}"#).args?.window == "W2")
        #expect(try request(#"{"cmd":"sidebar.projection.show","args":{"name":"mine"}}"#).args?.window == "W1")
        #expect(try request(#"{"cmd":"sidebar.projection.delete","target":"active","args":{"name":"mine"}}"#).args?.window == "W1")
        #expect(try request(#"{"cmd":"sidebar.projection.set","args":{"name":"mine","window":"W2"}}"#).args?.window == "W2")
    }
}
