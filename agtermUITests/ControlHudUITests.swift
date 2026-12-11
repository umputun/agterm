import XCTest

/// End-to-end coverage for `session.hud.*` over the real control socket: the store takes the session's
/// overlay slot, the app spawns the bundled painter into it, and `tree` reports the panel through its own
/// `hud` node. The read-back contract these pin is the one a polling script depends on — a HUD is never a
/// program overlay, `position` always carries its effective value, and `overlay result` refuses the slot.
@MainActor
final class ControlHudUITests: ControlAPITestCase {
    /// `XCUIApplication.terminate()` kills the app without running surface teardown, so a HUD left up would
    /// leave the painter spinning on a body file nothing deletes. Closing it first keeps the runner's
    /// machine clean; the assertions have all run by then.
    override func tearDown() async throws {
        _ = try? sendCommand(request(command: "session.hud.close"))
        try await super.tearDown()
    }

    /// THE defining property, and the only place it can be observed: with a HUD up — and after a click on
    /// the panel — the real keyboard must still reach the session's own shell. Nothing below can see this;
    /// the deck predicates are pure functions with no view of first responder, so all of `HudDeckGatesTests`
    /// stays green while the painter holds the keyboard.
    ///
    /// `tty` is the oracle rather than an echoed marker: it names WHICH pty read the line, so a steal
    /// cannot pass by the session happening to echo something.
    func testTheSessionKeepsKeyboardFocusWhileAHudIsUpAndWhenTheHudIsClicked() throws {
        let session = try activeSessionID()

        // injected into the surface, so this capture is independent of focus and gives the expected answer
        let sessionTTY = markerDir.appendingPathComponent("hud-session-tty")
        try assertOK(sendCommand(typeRequest(text: "tty > '\(sessionTTY.path)'\n", target: session, select: false)))
        let expected = try XCTUnwrap(pollMarker(sessionTTY, timeout: 12), "the session should report its tty")

        // the click below aims at the window's centre, so the panel has to be tall enough to cover it: the
        // width takes the maximum and the HEIGHT only follows the message, so the message supplies the rows.
        let tall = Array(repeating: "gathering", count: 24).joined(separator: " ")
        try assertOK(openHud(message: tall, detail: Array(repeating: "scanning", count: 24).joined(separator: " "),
                             spinner: "bar", sizePercent: 80))
        XCTAssertNotNil(pollHud(session, message: tall), "the hud should be up before typing")

        let whileUp = markerDir.appendingPathComponent("hud-focus-while-up")
        XCTAssertEqual(keyboardTypeUntilMarker("tty > '\(whileUp.path)'", file: whileUp), expected,
                       "an open hud must not take first responder from the session")

        clickPanelCentre()

        let afterClick = markerDir.appendingPathComponent("hud-focus-after-click")
        XCTAssertEqual(keyboardTypeUntilMarker("tty > '\(afterClick.path)'", file: afterClick), expected,
                       "a click on the panel must reach the session, never make the painter first responder")
        XCTAssertNotNil(hudNode(session), "and the hud must still be up throughout")
    }

    // MARK: - Helpers

    private func openHud(message: String, detail: String? = nil, spinner: String? = nil,
                         position: String? = nil, textColor: String? = nil,
                         sizePercent: Int? = nil, pane: String? = nil,
                         paneID: String? = nil) throws -> [String: Any] {
        var args: [String: Any] = ["message": message]
        if let detail { args["detail"] = detail }
        if let spinner { args["spinner"] = spinner }
        if let position { args["position"] = position }
        if let textColor { args["textColor"] = textColor }
        if let sizePercent { args["sizePercent"] = sizePercent }
        if let pane { args["pane"] = pane }
        if let paneID { args["paneID"] = paneID }
        return try sendCommand(request(command: "session.hud.open", args: args))
    }

    /// The middle of the DETAIL area, where a centred panel sits — not the middle of the window, which the
    /// sidebar pushes left of it. The sidebar's own row gives its right edge without hardcoding a width.
    private func clickPanelCentre() {
        let window = app.windows.firstMatch
        let frame = window.frame
        let sidebarRight = app.staticTexts["session-row"].firstMatch.frame.maxX
        let offset = CGVector(dx: (sidebarRight + frame.maxX) / 2 - frame.minX, dy: frame.height / 2)
        window.coordinate(withNormalizedOffset: .zero).withOffset(offset).click()
    }

    private func assertOK(_ response: @autoclosure () throws -> [String: Any]) throws {
        let value = try response()
        XCTAssertEqual(value["ok"] as? Bool, true, "the hud command should succeed: \(value)")
    }

    private func hudNode(_ id: String) -> [String: Any]? {
        (try? sessionNodeIfPresent(id: id))?["hud"] as? [String: Any]
    }

    /// Polls until the session's `hud` node carries `message`, returning it. A replacing open keeps the slot
    /// occupied throughout, so matching on the message rather than on presence is what separates the new
    /// panel from the one it replaced.
    private func pollHud(_ id: String, message: String, timeout: TimeInterval = 10) -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let hud = hudNode(id), hud["message"] as? String == message { return hud }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        return nil
    }

    private func request(command: String, target: String? = nil, args: [String: Any]? = nil) -> String {
        var object: [String: Any] = ["cmd": command]
        if let target { object["target"] = target }
        if let args { object["args"] = args }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}
