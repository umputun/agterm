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

    @Test(arguments: ["zmx.present", "catalog.subscribe", "session.overlay.job.run", "session.overlay.page.serve", "zmx.reset"])
    func streamAndAfterReplyCommandsAreRefused(_ cmd: String) {
        guard case .failure(let error) = build(#"{"cmd":"\#(cmd)"}"#) else { Issue.record("\(cmd) must be refused"); return }
        #expect(error.message == HtmlBridgeError.unsupported(cmd).message)
    }
}
