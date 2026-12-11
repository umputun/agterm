import XCTest

/// Hide and show through the control channel, judged by REAL keyboard and mouse input: `session.type` writes
/// under a visible overlay too, so only keys the user types show which surface owns the keyboard.
@MainActor
final class ControlOverlayVisibilityUITests: ControlAPITestCase {
    override var seededSettings: [String: Any]? {
        name.contains("TitleBarButton") || name.contains("StripHideButton") ? ["shownInterfaceElements": ["overlayToggle"]] : nil
    }

    func testAHiddenProgramOverlayGivesTheKeysToThePaneAndShowTakesThemBack() throws {
        let id = try activeSessionID()
        let sessionTTY = markerDir.appendingPathComponent("session-tty")
        let ttyValue = try XCTUnwrap(try typeUntilMarker("tty > '\(sessionTTY.path)'\n", target: id, file: sessionTTY,
                                                         select: false))
        let keys = markerDir.appendingPathComponent("overlay-keys")
        let pids = markerDir.appendingPathComponent("overlay-pids")
        try openProgram(id, command: "sh -c 'echo $$ >> \(pids.path); while IFS= read -r x; do printf \"%s\\n\" \"$x\" >> \(keys.path); done'")
        XCTAssertTrue(typeIntoCover("OVL1", marker: keys), "the overlay should own the keyboard before hiding")

        XCTAssertEqual(try visibility("hide", id)["text"] as? String, "hidden")
        XCTAssertTrue(poll(until: self.node(id)?["hiddenOverlays"] as? [String] == ["session"], timeout: 10))
        let afterHide = markerDir.appendingPathComponent("after-hide-tty")
        XCTAssertEqual(keyboardTypeUntilMarker("tty > '\(afterHide.path)'", file: afterHide), ttyValue,
                       "a hidden overlay hands the keyboard to the session's own terminal")

        XCTAssertEqual(try visibility("show", id)["text"] as? String, "shown")
        XCTAssertTrue(typeIntoCover("OVL2", marker: keys), "showing hands the keyboard back to the same program")
        XCTAssertEqual(try String(contentsOf: pids, encoding: .utf8).split(separator: "\n").count, 1,
                       "one program started and received both lines: hiding never restarted it")
    }

    private func openProgram(_ id: String, command: String, pane: String? = nil) throws {
        var args: [String: Any] = ["command": command]
        if let pane { args["pane"] = pane }
        let json = try JSONSerialization.data(withJSONObject: ["cmd": "session.overlay.open", "target": id, "args": args])
        let open = try sendCommand(String(decoding: json, as: UTF8.self))
        XCTAssertEqual(open["ok"] as? Bool, true, "overlay open should succeed: \(open)")
        usleep(800_000)
    }

    private func typeIntoCover(_ line: String, marker: URL) -> Bool {
        for _ in 0..<6 {
            app.typeText(line)
            app.typeKey(.return, modifierFlags: [])
            if poll(until: (try? String(contentsOf: marker, encoding: .utf8))?.contains(line) == true, timeout: 2.5) {
                return true
            }
        }
        return false
    }

    private func visibility(_ verb: String, _ id: String, pane: String? = nil) throws -> [String: Any] {
        let paneArg = pane.map { #","args":{"pane":"\#($0)"}"# } ?? ""
        let response = try sendCommand(#"{"cmd":"session.overlay.\#(verb)","target":"\#(id)"\#(paneArg)}"#)
        XCTAssertEqual(response["ok"] as? Bool, true, "\(verb) should succeed: \(response)")
        return response["result"] as? [String: Any] ?? [:]
    }

    private func node(_ id: String) -> [String: Any]? {
        guard let tree = try? sendCommand(#"{"cmd":"tree"}"#),
              let result = tree["result"] as? [String: Any], let root = result["tree"] as? [String: Any],
              let workspaces = root["workspaces"] as? [[String: Any]] else { return nil }
        return workspaces.flatMap { $0["sessions"] as? [[String: Any]] ?? [] }
            .first { ($0["id"] as? String)?.lowercased() == id.lowercased() }
    }
}
