import XCTest

@MainActor
final class ControlSessionGoUITests: ControlAPITestCase {
    override var seededSettings: [String: Any]? {
        name.contains("BackAndForward") ? ["shownInterfaceElements": ["backForward"]] : nil
    }

    func testSessionGoSelectsAPositionAndRefusesOnePastTheEnd() throws {
        let firstID = UUID(uuidString: "EEEE0000-0000-0000-0000-000000000011")!
        let secondID = UUID(uuidString: "FFFF0000-0000-0000-0000-000000000012")!
        let snapshot = """
        {"version":1,"selectedSessionID":"\(firstID.uuidString)","workspaces":[\
        {"id":"\(UUID().uuidString)","name":"workspace 1","sessions":[\
        {"id":"\(firstID.uuidString)","customName":null,"cwd":"\(NSHomeDirectory())"}]},\
        {"id":"\(UUID().uuidString)","name":"workspace 2","sessions":[\
        {"id":"\(secondID.uuidString)","customName":null,"cwd":"\(NSHomeDirectory())"}]}]}
        """
        try relaunch(withSnapshot: snapshot)

        let second = try sendCommand(#"{"cmd":"session.go","args":{"to":"2"}}"#)
        XCTAssertEqual(((second["result"] as? [String: Any])?["id"] as? String)?.lowercased(),
                       secondID.uuidString.lowercased(), "\(second)")
        XCTAssertTrue(pollActiveSessionID(secondID, timeout: 10))

        let pastEnd = try sendCommand(#"{"cmd":"session.go","args":{"to":"3"}}"#)
        XCTAssertEqual(pastEnd["ok"] as? Bool, false, "\(pastEnd)")
        XCTAssertEqual(pastEnd["error"] as? String, "no session at position 3: 2 navigable")
        XCTAssertTrue(pollActiveSessionID(secondID, timeout: 2), "a missed position should keep the selection")
    }

    func testBackAndForwardStepThroughVisitedSessionsByKeyMenuButtonAndControl() throws {
        let ids = (1 ... 3).map { UUID(uuidString: "AAAA0000-0000-0000-0000-00000000010\($0)")! }
        let sessions = ids.map { #"{"id":"\#($0.uuidString)","customName":null,"cwd":"\#(NSHomeDirectory())"}"# }
        let snapshot = """
        {"version":1,"selectedSessionID":"\(ids[0].uuidString)","workspaces":[\
        {"id":"\(UUID().uuidString)","name":"workspace 1","sessions":[\(sessions.joined(separator: ","))]}]}
        """
        try relaunch(withSnapshot: snapshot)
        let back = app.buttons["back-button"]
        let forward = app.buttons["forward-button"]
        XCTAssertTrue(back.waitForExistence(timeout: 10) && forward.exists, "the opted-in pair shows in the title bar")
        XCTAssertFalse(back.isEnabled, "nothing visited yet")
        XCTAssertEqual(try historyFlags(), [false, false])

        for id in ids.dropFirst() {
            app.typeKey(.downArrow, modifierFlags: [.command, .option])
            XCTAssertTrue(pollActiveSessionID(id, timeout: 10), "Next Session is a user move that records history")
        }
        XCTAssertTrue(poll(until: (try? self.historyFlags()) == [true, false], timeout: 5))
        XCTAssertEqual(navigateMenuEnabled(), ["Back": true, "Forward": false])

        app.typeKey("[", modifierFlags: .command)
        XCTAssertTrue(pollActiveSessionID(ids[1], timeout: 10), "Cmd-[ goes back one visit")
        XCTAssertTrue(poll(until: forward.isEnabled, timeout: 5), "a step back enables Forward")
        back.click()
        XCTAssertTrue(pollActiveSessionID(ids[0], timeout: 10), "the title-bar Back goes back again")
        XCTAssertTrue(poll(until: !back.isEnabled, timeout: 5), "the oldest visit disables Back")
        XCTAssertEqual(navigateMenuEnabled(), ["Back": false, "Forward": true])

        app.typeKey("]", modifierFlags: .command)
        XCTAssertTrue(pollActiveSessionID(ids[1], timeout: 10), "Cmd-] goes forward one visit")
        forward.click()
        XCTAssertTrue(pollActiveSessionID(ids[2], timeout: 10), "the title-bar Forward goes forward again")
        XCTAssertTrue(poll(until: !forward.isEnabled, timeout: 5), "the newest visit disables Forward")

        let reply = try sendCommand(#"{"cmd":"session.go","args":{"to":"back"}}"#)
        XCTAssertEqual(((reply["result"] as? [String: Any])?["id"] as? String)?.lowercased(),
                       ids[1].uuidString.lowercased(), "\(reply)")
        XCTAssertTrue(pollActiveSessionID(ids[1], timeout: 10))
        XCTAssertEqual(try historyFlags(), [true, true])
    }

    private func historyFlags() throws -> [Bool] {
        let response = try sendCommand(#"{"cmd":"tree"}"#)
        let tree = try XCTUnwrap((response["result"] as? [String: Any])?["tree"] as? [String: Any], "\(response)")
        return [tree["canGoBack"] as? Bool ?? false, tree["canGoForward"] as? Bool ?? false]
    }

    private func navigateMenuEnabled() -> [String: Bool] {
        let menu = app.menuBars.menuBarItems["Navigate"]
        menu.click()
        defer { app.typeKey(.escape, modifierFlags: []) }
        return ["Back", "Forward"].reduce(into: [:]) { $0[$1] = menu.menuItems[$1].isEnabled }
    }
}
