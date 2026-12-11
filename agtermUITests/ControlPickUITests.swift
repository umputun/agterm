import XCTest

/// End-to-end coverage for the native control picker. The control socket opens, polls, and cancels
/// real per-window `PickController` state, while XCUITest verifies the SwiftUI `pick-palette` and its
/// supplied rows. The background-window case keeps its target minimized so an implementation that
/// silently ignores `--window` is guaranteed to mutate the visible front window instead. The `.attention`
/// palette is covered here too: it shares the empty-query order bypass these pickers rely on.
@MainActor
final class ControlPickUITests: ControlAPITestCase {
    func testPickKeepsKeyboardAfterClosingBuiltInPalette() throws {
        app.menuBars.menuBarItems["Navigate"].click()
        let commandPalette = app.menuItems["Command Palette"]
        XCTAssertTrue(commandPalette.waitForExistence(timeout: 5))
        commandPalette.click()
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(identifier: "command-palette").firstMatch.waitForExistence(timeout: 5))

        let query = "picker owns this text"
        let pickID = try resultID(openPick(
            [["id": "existing", "label": "Existing"]],
            allowCustom: true
        ))
        XCTAssertTrue(pickPalette.waitForExistence(timeout: 10))
        app.typeText(query)

        XCTAssertTrue(app.paletteRow("pick-custom").waitForExistence(timeout: 5),
                      "palette-close focus retries must not send picker input to the terminal")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(try awaitTerminalResult(id: pickID)["query"] as? String, query)
    }

    // MARK: - Picker helpers

    private var pickPalette: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "pick-palette").firstMatch
    }

    private func openPick(
        _ items: [[String: Any]],
        prompt: String? = nil,
        query: String? = nil,
        allowCustom: Bool = false,
        selection: String? = nil,
        window: String? = nil
    ) throws -> [String: Any] {
        var args: [String: Any] = ["items": items]
        if let prompt { args["prompt"] = prompt }
        if let query { args["query"] = query }
        if allowCustom { args["allowCustom"] = true }
        if let selection { args["selection"] = selection }
        if let window { args["window"] = window }
        return try sendCommand(request(command: "pick.open", args: args))
    }

    private func resultID(_ response: [String: Any]) throws -> String {
        XCTAssertEqual(response["ok"] as? Bool, true, "pick.open should succeed: \(response)")
        return try XCTUnwrap((response["result"] as? [String: Any])?["id"] as? String,
                             "pick.open should return its id")
    }

    private func awaitTerminalResult(
        id: String,
        window: String? = nil,
        timeout: TimeInterval = 10
    ) throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(timeout)
        var latest: [String: Any]?
        repeat {
            var args: [String: Any] = [:]
            if let window { args["window"] = window }
            let response = try sendCommand(request(
                command: "pick.result",
                target: id,
                args: args.isEmpty ? nil : args
            ))
            XCTAssertEqual(response["ok"] as? Bool, true, "pick.result should succeed: \(response)")
            latest = (response["result"] as? [String: Any])?["pick"] as? [String: Any]
            if latest?["result"] as? String != "pending" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        } while Date() < deadline
        let result = try XCTUnwrap(latest, "pick.result should carry a pick result")
        XCTAssertNotEqual(result["result"] as? String, "pending", "picker should resolve before timeout")
        return result
    }

    // MARK: - Tree and window helpers

    private func request(command: String, target: String? = nil,
                         args: [String: Any]? = nil) -> String {
        var object: [String: Any] = ["cmd": command]
        if let target { object["target"] = target }
        if let args { object["args"] = args }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}
