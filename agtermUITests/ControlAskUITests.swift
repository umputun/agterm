import XCTest

@MainActor
final class ControlAskUITests: ControlAPITestCase {
    func testLeftPaneKeepsTypingWhileRightAskConsumesItsAnswer() throws {
        let received = markerDir.appendingPathComponent("right-input")
        let ready = markerDir.appendingPathComponent("right-ready")
        let command = "sh -c 'touch \"\(received.path)\"; printf ready > \"\(ready.path)\"; exec tee -a \"\(received.path)\"'"
        let session = try splitActiveSession()
        XCTAssertEqual(try typeUntilMarker(command + "\n", target: session, file: ready, select: false,
                                          pane: "right", attempts: 1, perAttempt: 10), "ready")
        let before = markerDir.appendingPathComponent("left-before")
        let leftTTY = try XCTUnwrap(typeUntilMarker("tty > '\(before.path)'\n", target: session, file: before, select: false, pane: "left"))
        XCTAssertEqual(try sendControlCommand("session.focus", target: session, args: ["pane": "left"])["ok"] as? Bool, true)
        let id = try openAskCLI(["--pane", "right", "--button", "stay=Stay"])
        XCTAssertTrue(askButton("stay").waitForExistence(timeout: 10))
        let after = markerDir.appendingPathComponent("left-after")
        XCTAssertEqual(keyboardTypeUntilMarker("tty > '\(after.path)'", file: after), leftTTY)
        XCTAssertEqual(try askResult(id)["result"] as? String, "pending")
        XCTAssertEqual(try Data(contentsOf: received).count, 0)
        askDialog.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).click()
        XCTAssertTrue(try pollSplitFocused(session, expected: true, timeout: 5))
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(try awaitAskResult(id)["id"] as? String, "stay")
        XCTAssertEqual(try Data(contentsOf: received).count, 0)
        XCTAssertEqual(try sendControlCommand("session.focus", target: session, args: ["pane": "left"])["ok"] as? Bool, true)
        let neutral = try openAsk([["id": "neutral", "label": "Answer"]], options: ["pane": "right"])
        clickAskButton("neutral")
        XCTAssertEqual(try awaitAskResult(neutral)["id"] as? String, "neutral")
        XCTAssertEqual(try sessionNode(id: session)["splitFocused"] as? Bool, false)
        let afterClick = markerDir.appendingPathComponent("left-after-answer-click")
        XCTAssertEqual(keyboardTypeUntilMarker("tty > '\(afterClick.path)'", file: afterClick), leftTTY)
    }

    func testAnsweredAskThenSocketCloseFocusesTheReselectedSession() throws {
        let neighbour = try activeSessionID()
        let before = markerDir.appendingPathComponent("neighbour-tty")
        let neighbourTTY = try XCTUnwrap(typeUntilMarker("tty > '\(before.path)'\n", target: neighbour, file: before, select: false))
        for style in ["terminal", "gui"] {
            let closing = try newSession("closing-\(style)", select: true)
            XCTAssertTrue(poll(until: (try? sessionNode(id: closing)["active"] as? Bool) == true, timeout: 10))
            let ask = try openAsk([["id": "close", "label": "Close"]], target: closing, options: ["style": style])
            XCTAssertTrue(askButton("close").waitForExistence(timeout: 10))
            app.typeKey(.return, modifierFlags: [])
            XCTAssertEqual(try awaitAskResult(ask)["id"] as? String, "close")
            XCTAssertEqual(try sendControlCommand("session.close", target: closing)["ok"] as? Bool, true)
            XCTAssertEqual(try sessionNode(id: neighbour)["active"] as? Bool, true)
            let after = markerDir.appendingPathComponent("neighbour-after-\(style)")
            XCTAssertEqual(keyboardTypeUntilMarker("tty > '\(after.path)'", file: after, attempts: 1, perAttempt: 5), neighbourTTY, style)
        }
    }

    private func newSession(_ name: String, select: Bool) throws -> String {
        let response = try sendControlCommand("session.new", args: ["name": name, "noSelect": !select])
        XCTAssertEqual(response["ok"] as? Bool, true)
        return try XCTUnwrap((response["result"] as? [String: Any])?["id"] as? String)
    }

    private func splitActiveSession() throws -> String {
        let session = try activeSessionID()
        XCTAssertEqual(try sendControlCommand("session.split", target: session, args: ["mode": "on"])["ok"] as? Bool, true)
        XCTAssertTrue(try pollSplit(session, timeout: 10))
        XCTAssertTrue(poll(until: terminalPanes.count == 2, timeout: 10))
        return session
    }

    private var terminalPanes: XCUIElementQuery {
        app.textViews.matching(NSPredicate(format: "label == %@", "Terminal"))
    }
}
