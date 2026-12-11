import Darwin
import XCTest

/// Control-channel e2e for the overlay lifecycle, the scratch terminal, and the split-pane commands
/// (session.split/scratch/focus/resize) plus the ⌘W cover-peel precedence. Subclass of
/// `ControlAPITestCase`.
@MainActor
final class ControlOverlaySplitUITests: ControlAPITestCase {
    // a sidebar click must restore focus to the cover ON TOP, not the pane behind it — otherwise the
    // cover's program silently stops receiving input.
    //
    // the pre-click line is load-bearing: it proves the cover's own auto-focus retry has FINISHED, so a
    // retry still in flight cannot take focus back and mask a steal.
    func testSidebarClickKeepsFocusOnOverlayNotPaneBehind() throws {
        let id = try activeSessionID()
        let pre = markerDir.appendingPathComponent("overlay-pre-click")
        let post = markerDir.appendingPathComponent("overlay-post-click")
        // retyping is NOT idempotent here — each `read` consumes one line — so the markers are polled.
        let ovlCmd = "sh -c 'IFS= read -r a; printf %s \"$a\" > \(pre.path); " +
            "IFS= read -r b; printf %s \"$b\" > \(post.path); cat'"
        let ovlJSON = try! JSONSerialization.data(withJSONObject:
            ["cmd": "session.overlay.open", "target": id, "args": ["command": ovlCmd, "sizePercent": 50]])
        let open = try sendCommand(String(data: ovlJSON, encoding: .utf8)!)
        XCTAssertEqual(open["ok"] as? Bool, true, "floating overlay open should succeed: \(open)")
        XCTAssertTrue(pollSessionOverlay(id: id, expected: true, timeout: 10), "the floating overlay should be up")
        usleep(800_000) // let the overlay surface attach, grab focus, and the shell reach the first `read`

        assertSidebarClickKeepsFocusOnCover(pre: pre, post: post, cover: "overlay")
    }

    /// Shared body of the two sidebar-click focus tests: prove the cover holds focus, click the covered
    /// session's own sidebar row (selection is a no-op, but the sidebar's focus-restore runs), then prove
    /// the keyboard still reaches the cover rather than the pane it sits on.
    private func assertSidebarClickKeepsFocusOnCover(pre: URL, post: URL, cover: String) {
        app.typeText("PRECLICK")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(pollMarker(pre, timeout: 12), "PRECLICK",
                       "the \(cover) must hold keyboard focus before the click (else this test can't assert a steal)")

        let row = app.staticTexts["session-row"].firstMatch
        XCTAssertTrue(row.isHittable, "the covered session's sidebar row should be clickable")
        row.click()
        usleep(500_000) // the sidebar's focus-restore runs off the click; no observable signal to poll on

        app.typeText("OVLCLICK")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(pollMarker(post, timeout: 12), "OVLCLICK",
                       "a sidebar click must restore focus to the \(cover), not the pane behind it")
    }

    // a FULL overlay opened in a BACKGROUND (non-selected) session must NOT steal keyboard first responder.
    // the overlay's auto-focus is gated on its deck slot being active (deckActive), so typing reaches the
    // still-visible active session, not the hidden overlay. guards the focus-steal bug where a revdiff overlay
    // in a non-active session silently swallowed input typed into the active session.
    func testBackgroundSessionOverlayDoesNotStealKeyboardFocus() throws {
        // seeded session A is the visible/active one.
        let tree = try sendCommand(#"{"cmd":"tree"}"#)
        let treeResult = try XCTUnwrap(tree["result"] as? [String: Any], "tree should carry a result")
        let root = try XCTUnwrap(treeResult["tree"] as? [String: Any], "result should carry a tree")
        let workspaces = try XCTUnwrap(root["workspaces"] as? [[String: Any]], "tree should list workspaces")
        let sessions = try XCTUnwrap(workspaces.first?["sessions"] as? [[String: Any]], "workspace should list sessions")
        let sessionA = try XCTUnwrap(sessions.first?["id"] as? String, "should have a seeded session id")

        // create a second session B; session.new focuses the new session, so re-select A to make B a
        // background (mounted-but-hidden) deck slot — the exact setup where the overlay opens out of view.
        let created = try sendCommand(#"{"cmd":"session.new"}"#)
        let sessionB = try XCTUnwrap((created["result"] as? [String: Any])?["id"] as? String,
                                     "session.new should return the new id")
        XCTAssertTrue(pollSessionCount(2, timeout: 10), "the second session should land")
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.select","target":"\#(sessionA)"}"#)["ok"] as? Bool, true,
                       "re-selecting A should succeed so B is the background session")

        // capture A's tty by injecting directly into its surface (focus-independent): the oracle for
        // "the keyboard reached the active session A".
        let ttyA = markerDir.appendingPathComponent("session-a-tty")
        let ttyAValue = try XCTUnwrap(typeUntilMarker("tty > '\(ttyA.path)'\n", target: sessionA, file: ttyA, select: false),
                                      "the active session A should report its tty")

        // open a FULL overlay (no sizePercent) in the BACKGROUND session B; its shell captures one keyboard
        // line into a marker then stays alive (cat). a captured marker would mean the hidden overlay stole
        // first responder.
        let ovlMarker = markerDir.appendingPathComponent("bg-overlay-keys")
        let ovlCmd = "sh -c 'IFS= read -r x; printf %s \"$x\" > \(ovlMarker.path); cat'"
        let ovlJSON = try! JSONSerialization.data(withJSONObject:
            ["cmd": "session.overlay.open", "target": sessionB, "args": ["command": ovlCmd]])
        XCTAssertEqual(try sendCommand(String(data: ovlJSON, encoding: .utf8)!)["ok"] as? Bool, true,
                       "opening a full overlay in the background session should succeed")
        XCTAssertTrue(pollSessionOverlay(id: sessionB, expected: true, timeout: 10), "B's overlay should be up")
        // give a buggy build ample time to grab focus and reach the overlay shell's `read`.
        usleep(800_000)

        // type via the real keyboard: with the fix it reaches the visible active session A (writing A's tty);
        // with the bug it goes to B's hidden overlay (writing ovlMarker, then swallowed by cat).
        let afterTTY = markerDir.appendingPathComponent("after-type-tty")
        // unwrap first so a nil (active session never received the keystrokes — the bug) reads clearly,
        // distinct from a non-nil-but-wrong tty (keystrokes reached some other surface).
        let afterValue = try XCTUnwrap(keyboardTTY(to: afterTTY),
                                       "keyboard input must reach the active session (its tty marker should be written)")
        XCTAssertEqual(afterValue, ttyAValue,
                       "keyboard input must reach the visible active session, not the background overlay")
        XCTAssertNil(pollMarker(ovlMarker, timeout: 0.3),
                     "the background session's overlay must NOT capture keyboard input")
    }

    // ⌘W peels stacked covers in z-order: a full overlay (zIndex 2) opened over a shown scratch (zIndex 1).
    // First ⌘W closes the overlay (scratch stays), second ⌘W hides the scratch, and the session survives both.
    func testCloseSessionShortcutPeelsStackedCoversInPrecedenceOrder() throws {
        let seededID = try activeSessionID()

        let onScratch = try sendCommand(#"{"cmd":"session.scratch","target":"active","args":{"mode":"on"}}"#)
        XCTAssertEqual(onScratch["ok"] as? Bool, true, "session.scratch on should succeed: \(onScratch)")
        XCTAssertTrue(pollActiveSessionScratch(true, timeout: 10), "the scratch should be shown")

        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(seededID)","args":{"command":"cat"}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "overlay open over the scratch should succeed: \(open)")
        XCTAssertTrue(pollSessionOverlay(id: seededID, expected: true, timeout: 10), "the overlay should be up over the scratch")

        app.activate()
        // ⌘W #1: the overlay is topmost, so it closes; the scratch stays shown.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollSessionOverlay(id: seededID, expected: false, timeout: 10), "⌘W #1 should close the overlay")
        XCTAssertTrue(pollActiveSessionScratch(true, timeout: 10), "the scratch should remain after the overlay closes")

        app.activate()
        // ⌘W #2: now the scratch is topmost, so it hides.
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollActiveSessionScratch(false, timeout: 10), "⌘W #2 should hide the scratch")
        XCTAssertTrue(pollSessionRowCount(1, timeout: 10), "the session survives peeling both covers")
    }

    // the COVERED side of the per-pane cover gate, the complement of the sibling-interactive test: while a
    // pane overlay is up the real keyboard must reach the OVERLAY and never the pane underneath it, and on
    // close the bounded `openPaneOverlays` focus retry must hand the keyboard back to that pane.
    func testPaneOverlayOwnsTheKeyboardOverItsPaneAndReturnsItOnClose() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.split","target":"\#(id)","args":{"mode":"on"}}"#)["ok"] as? Bool,
                       true, "opening the split should succeed")
        XCTAssertTrue(pollActiveSessionSplit(true, timeout: 10), "the split should be up")

        // a fresh split focuses the RIGHT pane; capture its identity by injection, focus-independently.
        let rightTTY = markerDir.appendingPathComponent("covered-pane-tty")
        let rightValue = try XCTUnwrap(typeUntilMarker("tty > '\(rightTTY.path)'\n", target: id, file: rightTTY,
                                                       select: false, pane: "right"),
                                       "the right pane should report its tty")

        let ovlMarker = markerDir.appendingPathComponent("covering-overlay-keys")
        let ovlCmd = "sh -c 'IFS= read -r x; printf %s \"$x\" > \(ovlMarker.path); cat'"
        let json = try! JSONSerialization.data(withJSONObject:
            ["cmd": "session.overlay.open", "target": id, "args": ["command": ovlCmd, "pane": "right"]])
        XCTAssertEqual(try sendCommand(String(data: json, encoding: .utf8)!)["ok"] as? Bool, true,
                       "opening the right pane overlay should succeed")
        XCTAssertTrue(pollPaneOverlays(id: id, contains: "right", timeout: 10), "the right pane overlay should be up")
        usleep(1_500_000) // let the overlay surface attach and finish its one-shot focus grab

        // one probe, two oracles: the overlay's `read` capturing the literal text proves it owns the
        // keyboard, and the redirect target never appearing proves the covered shell never ran it.
        app.activate()
        let leaked = markerDir.appendingPathComponent("covered-pane-leak")
        let probe = "tty>$M/\(leaked.lastPathComponent)"
        app.typeText(probe + "\n")
        XCTAssertEqual(pollMarker(ovlMarker, timeout: 12), probe,
                       "keyboard input must reach the overlay covering the focused pane")

        let close = try sendCommand(#"{"cmd":"session.overlay.close","target":"\#(id)","args":{"pane":"right"}}"#)
        XCTAssertEqual(close["ok"] as? Bool, true, "closing the pane overlay should succeed: \(close)")
        XCTAssertTrue(pollPaneOverlays(id: id, equals: nil, timeout: 10), "the pane overlay should be gone")

        let afterTTY = markerDir.appendingPathComponent("uncovered-pane-tty")
        let afterValue = try XCTUnwrap(keyboardTTY(to: afterTTY),
                                       "closing the overlay must return the keyboard to its pane")
        XCTAssertEqual(afterValue, rightValue, "focus must return to the pane the overlay covered, not the sibling")
        // checked last: the covered shell has run a later command by now, so a leaked probe has run too.
        XCTAssertFalse(FileManager.default.fileExists(atPath: leaked.path),
                       "the pane under its own overlay must not run what the overlay was typed")
    }

    /// Polls `tree` until the session's `paneOverlays` holds `pane`, whatever else it holds.
    private func pollPaneOverlays(id: String, contains pane: String, timeout: TimeInterval) -> Bool {
        poll(until: currentPaneOverlays(id: id)?.contains(pane) == true, timeout: timeout)
    }

    /// Polls `tree` until the session's `paneOverlays` equals `expected` exactly, nil asserting the field is
    /// absent. The ORDERED equality is what proves one slot cannot shadow the other.
    private func pollPaneOverlays(id: String, equals expected: [String]?, timeout: TimeInterval) -> Bool {
        poll(until: currentPaneOverlays(id: id) == expected, timeout: timeout)
    }

    /// The session's `paneOverlays` from a fresh `tree`; nil when the field is omitted or the session is gone.
    private func currentPaneOverlays(id: String) -> [String]? {
        (try? sessionNodeIfPresent(id: id))?["paneOverlays"] as? [String]
    }

    /// Polls `tree` (overlay state is not persisted to workspaces.json) until the session with `id` has
    /// `overlay` equal to `expected`. Absent/nil treated as false.
    private func pollSessionOverlay(id: String, expected: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let tree = try? sendCommand(#"{"cmd":"tree"}"#),
               let result = tree["result"] as? [String: Any],
               let t = result["tree"] as? [String: Any],
               let workspaces = t["workspaces"] as? [[String: Any]] {
                for ws in workspaces {
                    let sessions = ws["sessions"] as? [[String: Any]] ?? []
                    for s in sessions where (s["id"] as? String)?.lowercased() == id.lowercased() {
                        if (s["overlay"] as? Bool ?? false) == expected { return true }
                    }
                }
            }
            usleep(200_000)
        }
        return false
    }

    /// Polls `tree` (scratch state is not persisted to workspaces.json) until the ACTIVE session has
    /// `scratch` equal to `expected`. Absent/nil treated as false.
    private func pollActiveSessionScratch(_ expected: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let tree = try? sendCommand(#"{"cmd":"tree"}"#),
               let result = tree["result"] as? [String: Any],
               let t = result["tree"] as? [String: Any],
               let workspaces = t["workspaces"] as? [[String: Any]] {
                for ws in workspaces {
                    let sessions = ws["sessions"] as? [[String: Any]] ?? []
                    for s in sessions where (s["active"] as? Bool ?? false) {
                        if (s["scratch"] as? Bool ?? false) == expected { return true }
                    }
                }
            }
            usleep(200_000)
        }
        return false
    }
}
