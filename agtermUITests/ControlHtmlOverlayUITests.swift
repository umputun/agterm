import AppKit
import XCTest

@MainActor
final class ControlHtmlOverlayUITests: ControlAPITestCase {
    private var pageDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        pageDir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-html-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: pageDir, withIntermediateDirectories: true)
        try writePage("a.html", title: "agterm: enter your password",
                      body: #"<p>hello artifact</p><a href="b.html">next page</a><input aria-label="field">"#)
        try writePage("b.html", title: "Artifact B", body: "<p>second page</p>")
    }

    override func tearDown() async throws {
        if let pageDir { try? FileManager.default.removeItem(at: pageDir) }
        try await super.tearDown()
    }

    func testPageRendersRefusesProgramReadsAndClosesWithCommandW() throws {
        let id = try activeSessionID()
        let open = try sendCommand(openRequest(id))
        XCTAssertEqual(open["ok"] as? Bool, true, "html open should succeed: \(open)")
        XCTAssertTrue(pollPage(id: id) { $0["state"] as? String == "loaded" && $0["title"] as? String == "agterm: enter your password" },
                      "the page should load and report its title")
        XCTAssertTrue(app.webViews.staticTexts["hello artifact"].waitForExistence(timeout: 10), "the page should render")

        let result = try sendCommand(#"{"cmd":"session.overlay.result","target":"\#(id)"}"#)
        XCTAssertEqual(result["error"] as? String, "no overlay result: the slot holds an html page", "\(result)")
        let text = try sendCommand(#"{"cmd":"session.overlay.text","target":"\#(id)"}"#)
        XCTAssertEqual(text["error"] as? String, "no overlay to read: the slot holds an html page", "\(text)")

        app.activate()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollOverlay(id: id, expected: false), "⌘W should close the page")
        XCTAssertTrue(pollSessionRowCount(1, timeout: 10), "⌘W must not close the session behind the page")
    }

    func testAMarkdownFileRendersAndTheTreeNamesItsSource() throws {
        let id = try activeSessionID()
        let doc = pageDir.appendingPathComponent("notes.md")
        try "# Rendered Heading\n\nsome *text* and [the guide](guide.md)\n".write(to: doc, atomically: true, encoding: .utf8)
        try "# Guide Heading\n".write(to: pageDir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"markdownFile":"\#(doc.path)","navigation":true}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "markdown open should succeed: \(open)")
        XCTAssertTrue(pollPage(id: id) {
            ($0["markdown"] as? String)?.hasSuffix("/notes.md") == true && $0["file"] == nil && $0["state"] as? String == "loaded"
                && $0["navigation"] as? Bool == true
        }, "the tree should name the markdown source and its navigation")
        XCTAssertTrue(app.webViews.staticTexts["Rendered Heading"].waitForExistence(timeout: 10), "the markdown should render")
        XCTAssertEqual(app.staticTexts["htmlOverlay.identity"].value as? String, "notes.md")

        app.webViews.links["the guide"].click()
        XCTAssertTrue(app.webViews.staticTexts["Guide Heading"].waitForExistence(timeout: 10), "the linked file should render")
        XCTAssertTrue(pollPage(id: id) {
            ($0["page"] as? String)?.hasSuffix("/guide.md") == true && $0["canGoBack"] as? Bool == true
                && ($0["markdown"] as? String)?.hasSuffix("/notes.md") == true
        }, "the tree should report the linked page and its history while keeping the source")
        XCTAssertEqual(app.staticTexts["htmlOverlay.identity"].value as? String, "guide.md")
        let back = try sendCommand(#"{"cmd":"session.overlay.navigate","target":"\#(id)","args":{"to":"back"}}"#)
        XCTAssertEqual(back["ok"] as? Bool, true, "navigate back should succeed: \(back)")
        XCTAssertTrue(app.webViews.staticTexts["Rendered Heading"].waitForExistence(timeout: 10), "back should show the first file")
        XCTAssertTrue(pollPage(id: id) { ($0["page"] as? String)?.hasSuffix("/notes.md") == true && $0["canGoForward"] as? Bool == true },
                      "the tree should report the first file with forward history")
        app.buttons["htmlOverlay.close"].click()
        XCTAssertTrue(pollOverlay(id: id, expected: false), "the strip's close button should close the page")
    }

    func testATextFileRendersAtItsLineAndTheTreeNamesItsSource() throws {
        let id = try activeSessionID()
        let file = pageDir.appendingPathComponent("main.go")
        try "package main\n\n// Rendered Text Line\n".write(to: file, atomically: true, encoding: .utf8)
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"textFile":"\#(file.path)","line":3}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "text open should succeed: \(open)")
        XCTAssertTrue(pollPage(id: id) {
            let text = $0["text"] as? [String: Any]
            return (text?["file"] as? String)?.hasSuffix("/main.go") == true && text?["language"] as? String == "go"
                && text?["line"] as? Int == 3 && $0["file"] == nil && $0["state"] as? String == "loaded"
        }, "the tree should name the text source, its language and line")
        let rendered = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "Rendered Text Line", "Rendered Text Line")
        XCTAssertTrue(app.webViews.staticTexts.matching(rendered).firstMatch.waitForExistence(timeout: 10), "the text should render")
        XCTAssertEqual(app.staticTexts["htmlOverlay.identity"].value as? String, "main.go")
        app.buttons["htmlOverlay.close"].click()
        XCTAssertTrue(pollOverlay(id: id, expected: false), "the strip's close button should close the page")
    }

    func testALogPageFollowsAppendsAndFollowTogglesThroughControl() throws {
        let id = try activeSessionID()
        let file = pageDir.appendingPathComponent("app.log")
        try "first log line\nsecond log line\n".write(to: file, atomically: true, encoding: .utf8)
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"textFile":"\#(file.path)","tail":50,"followFile":true}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "log open should succeed: \(open)")
        XCTAssertTrue(pollPage(id: id) {
            let text = $0["text"] as? [String: Any]
            return text?["tail"] as? Int == 50 && text?["following"] as? Bool == true && text?["lines"] as? Int == 2
        }, "the tree should report the log page's limit, follow state and lines")

        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("third log line\n".utf8))
        try handle.close()
        XCTAssertTrue(pollPage(id: id) { ($0["text"] as? [String: Any])?["lines"] as? Int == 3 }, "the appended line should be read")
        let appended = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "third log line", "third log line")
        XCTAssertTrue(app.webViews.staticTexts.matching(appended).firstMatch.waitForExistence(timeout: 10), "the appended line should show")

        let off = try sendCommand(#"{"cmd":"session.overlay.follow","target":"\#(id)","args":{"mode":"off"}}"#)
        XCTAssertEqual((off["result"] as? [String: Any])?["text"] as? String, "paused", "\(off)")
        XCTAssertTrue(pollPage(id: id) { ($0["text"] as? [String: Any])?["following"] as? Bool == false })
        let on = try sendCommand(#"{"cmd":"session.overlay.follow","target":"\#(id)","args":{"mode":"on"}}"#)
        XCTAssertEqual((on["result"] as? [String: Any])?["text"] as? String, "following", "\(on)")
        XCTAssertTrue(pollPage(id: id) { ($0["text"] as? [String: Any])?["following"] as? Bool == true })
        app.buttons["htmlOverlay.close"].click()
        XCTAssertTrue(pollOverlay(id: id, expected: false), "the strip's close button should close the page")
    }

    func testCommandFOverAFloatingTextPageSearchesThePageAndLeavesTheTerminalSearch() throws {
        let id = try activeSessionID()
        app.activate()
        app.typeKey("f", modifierFlags: .command)
        XCTAssertTrue(app.textFields["search-field"].waitForExistence(timeout: 10), "⌘F with no page opens the terminal search")
        let file = pageDir.appendingPathComponent("notes.txt")
        try "alpha\nbeta\n".write(to: file, atomically: true, encoding: .utf8)
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"textFile":"\#(file.path)","sizePercent":60}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "text open should succeed: \(open)")
        XCTAssertTrue(pollPage(id: id) { $0["state"] as? String == "loaded" })

        app.typeKey("f", modifierFlags: .command)
        app.typeKey("b", modifierFlags: [])

        XCTAssertTrue(pollPage(id: id) { ($0["text"] as? [String: Any]).flatMap { $0["search"] as? [String: Any] }?["query"] as? String == "b" },
                      "⌘F over the page focuses its field, so the typed letter becomes the page's query")
        XCTAssertTrue(app.textFields["search-field"].exists, "the terminal search behind the page stays open")
        app.buttons["htmlOverlay.close"].click()
        XCTAssertTrue(pollOverlay(id: id, expected: false))
    }

    func testCommandFWithAPageOverTheOtherPaneSearchesTheFocusedTerminal() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.split","target":"\#(id)","args":{"mode":"on"}}"#)["ok"] as? Bool, true)
        let file = pageDir.appendingPathComponent("notes.txt")
        try "alpha\n".write(to: file, atomically: true, encoding: .utf8)
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"textFile":"\#(file.path)","pane":"left"}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "pane text open should succeed: \(open)")
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.focus","target":"\#(id)","args":{"pane":"right"}}"#)["ok"] as? Bool, true)

        app.activate()
        app.typeKey("f", modifierFlags: .command)

        XCTAssertTrue(app.textFields["search-field"].waitForExistence(timeout: 10), "the focused right pane opens its terminal search")
    }

    func testWithoutNavigationThePageShowsItsSourceAndACloseButton() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(openRequest(id))["ok"] as? Bool, true)
        XCTAssertTrue(app.webViews.staticTexts["hello artifact"].waitForExistence(timeout: 10))
        XCTAssertTrue(pollPage(id: id) { $0["title"] as? String == "agterm: enter your password" })
        XCTAssertEqual(app.staticTexts["htmlOverlay.identity"].value as? String, "a.html", "the page title never replaces the file name")
        XCTAssertEqual(app.staticTexts["htmlOverlay.title"].value as? String, "agterm: enter your password",
                       "the page title shows as its own element beside the file name")
        XCTAssertFalse(app.buttons["htmlOverlay.back"].exists, "no navigation buttons without --navigation")
        app.buttons["htmlOverlay.close"].click()
        XCTAssertTrue(pollOverlay(id: id, expected: false), "the strip's close button should close the page")
    }

    func testToolbarAndControlNavigateTheSameHistory() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(openRequest(id, navigation: true))["ok"] as? Bool, true)
        XCTAssertTrue(poll(until: self.sessionTreeNode(id).flatMap { ($0["htmlOverlays"] as? [[String: Any]])?.first?["navigation"] as? Bool } == true,
                           timeout: 10), "the tree should report the toolbar")
        let link = app.webViews.links["next page"]
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the link should render")
        XCTAssertTrue(pollPage(id: id) { $0["title"] as? String == "agterm: enter your password" })
        XCTAssertEqual(app.staticTexts["htmlOverlay.identity"].value as? String, "a.html", "the toolbar names the file, never the page title")
        link.click()
        XCTAssertTrue(pollPage(id: id) { ($0["page"] as? String)?.hasSuffix("/b.html") == true && $0["canGoBack"] as? Bool == true },
                      "clicking a link inside the grant should navigate in place")
        XCTAssertTrue(poll(until: self.app.staticTexts["htmlOverlay.identity"].value as? String == "b.html", timeout: 10))

        app.buttons["htmlOverlay.back"].click()
        XCTAssertTrue(pollPage(id: id) { ($0["page"] as? String)?.hasSuffix("/a.html") == true }, "the toolbar back button should step back")

        let forward = try sendCommand(#"{"cmd":"session.overlay.navigate","target":"\#(id)","args":{"to":"forward"}}"#)
        XCTAssertEqual(forward["ok"] as? Bool, true, "navigate forward should succeed: \(forward)")
        XCTAssertTrue(pollPage(id: id) { ($0["page"] as? String)?.hasSuffix("/b.html") == true }, "navigate forward should step forward")

        let reload = try sendCommand(#"{"cmd":"session.overlay.reload","target":"\#(id)"}"#)
        XCTAssertEqual(reload["ok"] as? Bool, true, "reload should succeed: \(reload)")
        XCTAssertTrue(pollPage(id: id) { ($0["page"] as? String)?.hasSuffix("/a.html") == true && $0["state"] as? String == "loaded" },
                      "reload without --current should load the original file again")

        app.buttons["htmlOverlay.close"].click()
        XCTAssertTrue(pollOverlay(id: id, expected: false), "the toolbar close button should close the page")
    }

    func testClickingAPanePageTakesSplitFocusAndCommandWClosesThatPage() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.split","target":"\#(id)","args":{"mode":"on"}}"#)["ok"] as? Bool, true)
        XCTAssertTrue(try pollSplit(id, timeout: 10), "the split should be shown")
        let focusLeft = try sendCommand(#"{"cmd":"session.focus","target":"\#(id)","args":{"pane":"left"}}"#)
        XCTAssertEqual(focusLeft["ok"] as? Bool, true, "\(focusLeft)")
        XCTAssertTrue(try pollSplitFocused(id, expected: false, timeout: 10))

        XCTAssertEqual(try sendCommand(openRequest(id, pane: "right"))["ok"] as? Bool, true)
        let text = app.webViews.staticTexts["hello artifact"]
        XCTAssertTrue(text.waitForExistence(timeout: 10), "the pane page should render")
        XCTAssertTrue(try pollSplitFocused(id, expected: false, timeout: 3), "opening on the unfocused pane must not move focus")

        text.click()
        XCTAssertTrue(try pollSplitFocused(id, expected: true, timeout: 10), "clicking the pane page should focus its pane")

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollPaneOverlays(id: id, expected: []), "⌘W should close the focused pane's page")
        XCTAssertTrue(try pollSplit(id, timeout: 10), "⌘W must not collapse the split under the page")
    }

    func testABackgroundOpenLeavesTheKeyboardWithTheActiveTerminal() throws {
        let background = try activeSessionID()
        let created = try sendCommand(#"{"cmd":"session.new"}"#)
        let active = try XCTUnwrap((created["result"] as? [String: Any])?["id"] as? String)
        XCTAssertTrue(pollActiveSessionID(try XCTUnwrap(UUID(uuidString: active)), timeout: 10))

        XCTAssertEqual(try sendCommand(openRequest(background))["ok"] as? Bool, true)
        XCTAssertTrue(pollPage(id: background) { $0["file"] != nil }, "the background page should be open")

        app.activate()
        let marker = pageDir.appendingPathComponent("typed")
        XCTAssertNotNil(keyboardTypeUntilMarker("echo typed > '\(marker.path)'", file: marker),
                        "typing should still reach the active session's terminal")
    }

    func testFocusReturnsToThePageAfterThePaletteCloses() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(openRequest(id))["ok"] as? Bool, true)
        let field = app.webViews.textFields["field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the page's field should render")
        field.click()

        app.menuBars.menuBarItems["Navigate"].click()
        let palette = app.menuItems["Command Palette"]
        XCTAssertTrue(palette.waitForExistence(timeout: 5), "Navigate menu should offer the palette")
        palette.click()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5), "the palette should open")
        app.typeKey(.escape, modifierFlags: [])

        app.typeText("abc")
        XCTAssertTrue(poll(until: (field.value as? String ?? "").contains("abc"), timeout: 5),
                      "keystrokes after the palette closes should reach the page")
    }

    func testAFloatingPageRendersResizesAndClosesLikeAProgramOverlay() throws {
        let id = try activeSessionID()
        let file = pageDir.appendingPathComponent("a.html").path
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"html":"\#(file)","sizePercent":60}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "a floating html open should succeed: \(open)")
        XCTAssertTrue(app.webViews.staticTexts["hello artifact"].waitForExistence(timeout: 10), "the floating page should render")
        XCTAssertTrue(poll(until: self.sessionTreeNode(id)?["overlaySizePercent"] as? Int == 60, timeout: 10))
        let window = app.windows.firstMatch.frame
        let floating = app.webViews.firstMatch.frame
        XCTAssertLessThan(floating.width, window.width * 0.7, "a 60% page should not span the window")

        let grow = try sendCommand(#"{"cmd":"session.overlay.resize","target":"\#(id)","args":{"sizePercent":80}}"#)
        XCTAssertEqual(grow["ok"] as? Bool, true, "\(grow)")
        XCTAssertTrue(poll(until: self.sessionTreeNode(id)?["overlaySizePercent"] as? Int == 80, timeout: 10))
        XCTAssertTrue(poll(until: app.webViews.firstMatch.frame.width > floating.width + 20, timeout: 10),
                      "resizing should grow the page without reloading it away")
        let full = try sendCommand(#"{"cmd":"session.overlay.resize","target":"\#(id)","args":{"full":true}}"#)
        XCTAssertEqual(full["ok"] as? Bool, true, "\(full)")
        XCTAssertTrue(poll(until: self.sessionTreeNode(id)?["overlaySizePercent"] == nil, timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["hello artifact"].exists, "the page should survive the resizes")

        app.activate()
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollOverlay(id: id, expected: false), "⌘W should close the page")
    }

    func testTheBackingShowsUnderAnUnstyledPageAndAnAuthoredBodyCoversIt() throws {
        let id = try activeSessionID()
        try writePage("plain.html", title: "Plain", body: "<p>plain page</p>")
        try writePage("white.html", title: "White", body: "<style>body { background: white }</style><p>white page</p>")

        let plain = pageDir.appendingPathComponent("plain.html").path
        XCTAssertEqual(try sendCommand(##"{"cmd":"session.overlay.open","target":"\##(id)","args":{"html":"\##(plain)","color":"#c02040"}}"##)["ok"] as? Bool, true)
        XCTAssertTrue(app.webViews.staticTexts["plain page"].waitForExistence(timeout: 10))
        let backing = try bottomPixel(of: app.webViews.firstMatch)
        XCTAssertEqual(backing.redComponent, 0xC0 / 255.0, accuracy: 0.08, "the --background-color backing should show: \(backing)")
        XCTAssertEqual(backing.blueComponent, 0x40 / 255.0, accuracy: 0.08, "\(backing)")
        XCTAssertTrue(try sendCommand(#"{"cmd":"session.overlay.close","target":"\#(id)"}"#)["ok"] as? Bool == true)

        let white = pageDir.appendingPathComponent("white.html").path
        XCTAssertEqual(try sendCommand(##"{"cmd":"session.overlay.open","target":"\##(id)","args":{"html":"\##(white)","color":"#c02040"}}"##)["ok"] as? Bool, true)
        XCTAssertTrue(app.webViews.staticTexts["white page"].waitForExistence(timeout: 10))
        let page = try bottomPixel(of: app.webViews.firstMatch)
        XCTAssertGreaterThan(page.blueComponent, 0.9, "an authored body background should fill the viewport: \(page)")
    }

    func testAnAskOverAPageKeepsTheKeyboardWhenFocusIsRestored() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(openRequest(id))["ok"] as? Bool, true)
        let field = app.webViews.textFields["field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the page's field should render")
        field.click()

        let ask = try openAsk([["id": "ok", "label": "OK"]], target: id)
        XCTAssertTrue(askButton("ok").waitForExistence(timeout: 10), "the ask should show over the page")
        app.menuBars.menuBarItems["Navigate"].click()
        let palette = app.menuItems["Command Palette"]
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        palette.click()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])

        app.typeKey(.return, modifierFlags: [])
        XCTAssertEqual(try awaitAskResult(ask)["id"] as? String, "ok", "Return after the palette should answer the ask")
        XCTAssertEqual(field.value as? String ?? "", "", "no keystroke may reach the page behind the ask")
    }

    func testClickingASessionPageBesideAPaneAskKeepsTheKeyboardAfterThePalette() throws {
        let id = try activeSessionID()
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.split","target":"\#(id)","args":{"mode":"on"}}"#)["ok"] as? Bool, true)
        XCTAssertTrue(try pollSplit(id, timeout: 10), "the split should be shown")
        XCTAssertEqual(try sendCommand(openRequest(id))["ok"] as? Bool, true)
        let field = app.webViews.textFields["field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the page's field should render")

        let ask = try openAsk([["id": "ok", "label": "OK"]], target: id, options: ["pane": "right"])
        XCTAssertTrue(askButton("ok").waitForExistence(timeout: 10), "the pane ask should show over the page")
        field.click()
        app.typeText("abc")
        XCTAssertTrue(poll(until: (field.value as? String ?? "").contains("abc"), timeout: 5),
                      "a click on the page beside the ask should give the page the keyboard")

        app.menuBars.menuBarItems["Navigate"].click()
        let palette = app.menuItems["Command Palette"]
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        palette.click()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.escape, modifierFlags: [])

        app.typeText("xyz")
        XCTAssertTrue(poll(until: (field.value as? String ?? "").contains("abcxyz"), timeout: 5),
                      "the page should keep the keyboard after the palette closes: \(field.value ?? "nil")")
        XCTAssertEqual(try askResult(ask)["result"] as? String, "pending")
    }

    func testAUrlPageRendersClosesWithCommandWAndARefusedOneShowsTheError() throws {
        let id = try activeSessionID()
        try writePage("served.html", title: "Served", body: "<p>served page</p>")
        let port = Int.random(in: 40000..<60000)
        let server = #"/usr/bin/python3 -m http.server \#(port) --bind 127.0.0.1 --directory \#(pageDir.path)"#
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.new","args":{"command":"\#(server)","noSelect":true}}"#)["ok"] as? Bool, true)
        let served = "http://127.0.0.1:\(port)/served.html"
        XCTAssertTrue(poll(until: (try? Data(contentsOf: URL(string: served)!)) != nil, timeout: 15), "the page server should start")
        let open = { (url: String) in
            try self.sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"url":"\#(url)"}}"#)
        }

        XCTAssertEqual(try open(served)["ok"] as? Bool, true)
        XCTAssertTrue(app.webViews.staticTexts["served page"].waitForExistence(timeout: 10), "the served page should render")
        XCTAssertTrue(pollPage(id: id) { $0["url"] as? String == served && $0["file"] == nil })
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollOverlay(id: id, expected: false), "⌘W should close the url page")

        XCTAssertEqual(try open("http://127.0.0.1:\(port + 1)/")["ok"] as? Bool, true)
        XCTAssertTrue(app.descendants(matching: .any)["htmlOverlay.error"].waitForExistence(timeout: 10),
                      "a refused connection should show the error panel")
        XCTAssertTrue(pollPage(id: id) { $0["state"] as? String == "failed" })
    }

    func testAChromelessLoopbackPageHasNoStripAndKeepsItsFramesOnItsOrigin() throws {
        let id = try activeSessionID()
        let port = Int.random(in: 40000..<60000)
        try writePage("inner.html", title: "Inner", body: "<p>same origin frame</p>")
        try writePage("other.html", title: "Other", body: "<p>other origin frame</p>")
        try writePage("parent.html", title: "Parent",
                      body: #"<p>parent page</p><iframe src="/inner.html"></iframe><iframe src="http://localhost:\#(port)/other.html"></iframe>"#)
        let server = #"/usr/bin/python3 -m http.server \#(port) --bind 127.0.0.1 --directory \#(pageDir.path)"#
        XCTAssertEqual(try sendCommand(#"{"cmd":"session.new","args":{"command":"\#(server)","noSelect":true}}"#)["ok"] as? Bool, true)
        let parent = "http://127.0.0.1:\(port)/parent.html"
        XCTAssertTrue(poll(until: (try? Data(contentsOf: URL(string: parent)!)) != nil, timeout: 15), "the page server should start")
        let open = { (chromeless: Bool) in
            try self.sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"url":"\#(parent)","chromeless":\#(chromeless)}}"#)
        }

        XCTAssertEqual(try open(false)["ok"] as? Bool, true)
        XCTAssertTrue(app.webViews.staticTexts["other origin frame"].waitForExistence(timeout: 10),
                      "the localhost frame should render in a page with a strip")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollOverlay(id: id, expected: false), "⌘W should close the page with a strip")

        let chromeless = try open(true)
        XCTAssertEqual(chromeless["ok"] as? Bool, true, "a chromeless loopback page should open: \(chromeless)")
        XCTAssertTrue(app.webViews.staticTexts["same origin frame"].waitForExistence(timeout: 10), "the same-origin frame should render")
        XCTAssertTrue(pollPage(id: id) { $0["chromeless"] as? Bool == true && $0["state"] as? String == "loaded" })
        XCTAssertFalse(app.staticTexts["htmlOverlay.identity"].exists, "a chromeless page has no strip")
        XCTAssertFalse(app.webViews.staticTexts["other origin frame"].exists, "a chromeless page must not load another origin's frame")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollOverlay(id: id, expected: false), "⌘W should close the chromeless page")
    }

    func testAChromelessPageHasNoStripAndCommandWClosesItPastTheKeysItSwallows() throws {
        let id = try activeSessionID()
        let script = "<script>let n = 0; document.addEventListener('keydown', e => { e.preventDefault(); n += 1; "
            + "document.title = 'keys ' + n }, true)</script>"
        try writePage("bare.html", title: "keys 0", body: "<p>bare page</p>\(script)")
        let file = pageDir.appendingPathComponent("bare.html").path
        let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"html":"\#(file)","javascript":true,"chromeless":true}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "chromeless open should succeed: \(open)")
        let text = app.webViews.staticTexts["bare page"]
        XCTAssertTrue(text.waitForExistence(timeout: 10), "the page should render")
        XCTAssertTrue(pollPage(id: id) { $0["title"] as? String == "keys 0" && $0["chromeless"] as? Bool == true })
        XCTAssertFalse(app.staticTexts["htmlOverlay.identity"].exists, "a chromeless page has no strip")
        XCTAssertFalse(app.buttons["htmlOverlay.close"].exists, "a chromeless page has no strip close button")

        text.click()
        app.typeKey("k", modifierFlags: [])
        XCTAssertTrue(pollPage(id: id) { ($0["title"] as? String)?.hasPrefix("keys ") == true && $0["title"] as? String != "keys 0" },
                      "the page's keydown handler should see an ordinary key before ⌘W is tried")

        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(pollOverlay(id: id, expected: false), "⌘W should close a chromeless page that swallows every keydown")
        XCTAssertTrue(pollSessionRowCount(1, timeout: 10), "⌘W must not close the session behind the page")
    }

    private func bottomPixel(of element: XCUIElement) throws -> NSColor {
        let image = element.screenshot().image
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let rep = NSBitmapImageRep(cgImage: cg)
        let color = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh - 12))
        return color.usingColorSpace(.sRGB) ?? color
    }

    func testAPageRunsItsOwnScriptOnlyWithJs() throws {
        let id = try activeSessionID()
        try writePage("scripted.html", title: "no script", body: "<p>scripted</p><script>document.title = 'script ran'</script>")
        let file = pageDir.appendingPathComponent("scripted.html").path
        for javascript in [false, true] {
            let flag = javascript ? #","javascript":true"# : ""
            let open = try sendCommand(#"{"cmd":"session.overlay.open","target":"\#(id)","args":{"html":"\#(file)"\#(flag)}}"#)
            XCTAssertEqual(open["ok"] as? Bool, true, "open should succeed: \(open)")
            let title = javascript ? "script ran" : "no script"
            XCTAssertTrue(pollPage(id: id) {
                $0["state"] as? String == "loaded" && $0["title"] as? String == title && $0["javascript"] as? Bool == javascript
            }, "with javascript \(javascript) the page should report title \(title)")
            XCTAssertTrue(try sendCommand(#"{"cmd":"session.overlay.close","target":"\#(id)"}"#)["ok"] as? Bool == true)
            XCTAssertTrue(pollOverlay(id: id, expected: false))
        }
    }

    func testARightClickPasteOfAnImageOnAnAcceptingPageReachesItAsAPath() throws {
        let id = try openInbox()
        seedPasteboard { $0.setData(Self.png, forType: .png) }

        app.webViews.textViews["second"].rightClick()
        try XCTUnwrap(presentedMenuItem("Paste"), "the context menu should offer Paste").click()

        XCTAssertTrue(pollPage(id: id) {
            guard let title = $0["title"] as? String else { return false }
            return title.hasPrefix("files:paste:/") && title.hasSuffix(".png")
        }, "the page should get the image as a path: \(String(describing: sessionTreeNode(id)?["htmlOverlays"]))")
    }

    func testARightClickPasteOfTextOnAnAcceptingPageLandsInTheFieldClicked() throws {
        _ = try openInbox()
        seedPasteboard { $0.setString("right-click marker", forType: .string) }
        let first = app.webViews.textViews["first"]
        let second = app.webViews.textViews["second"]

        first.click()
        second.rightClick()
        try XCTUnwrap(presentedMenuItem("Paste"), "the context menu should offer Paste").click()

        XCTAssertTrue(poll(until: (second.value as? String) == "right-click marker", timeout: 10),
                      "the text should land in the field clicked, got \(String(describing: second.value))")
        XCTAssertEqual(first.value as? String ?? "", "")
    }

    private static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }()

    private func openInbox() throws -> String {
        let id = try activeSessionID()
        try writePage("inbox.html", title: "inbox", body: """
            <textarea aria-label="first"></textarea><textarea aria-label="second"></textarea><script>
            addEventListener('agterm:files', e => { document.title = 'files:' + e.detail.kind + ':' + e.detail.paths.join(','); });
            document.addEventListener('paste', e => { if (e.clipboardData.files.length) document.title = 'paste event'; });
            </script>
            """)
        let file = pageDir.appendingPathComponent("inbox.html").path
        let open = try sendCommand(
            #"{"cmd":"session.overlay.open","target":"\#(id)","args":{"html":"\#(file)","cwd":"\#(pageDir.path)","javascript":true,"acceptFiles":true}}"#)
        XCTAssertEqual(open["ok"] as? Bool, true, "the accepting page should open: \(open)")
        XCTAssertTrue(pollPage(id: id) { $0["state"] as? String == "loaded" && $0["acceptFiles"] as? Bool == true })
        XCTAssertTrue(app.webViews.textViews["second"].waitForExistence(timeout: 10), "the page should render its fields")
        return id
    }

    // the closed Edit menu also holds a Paste item; only the presented context-menu one is hittable
    private func presentedMenuItem(_ title: String, timeout: TimeInterval = 5) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let matches = app.menuItems.matching(identifier: title).allElementsBoundByIndex
            if let hit = matches.first(where: { $0.exists && $0.isHittable }) { return hit }
            usleep(150_000)
        }
        return nil
    }

    private func writePage(_ name: String, title: String, body: String) throws {
        let html = "<!doctype html><html><head><title>\(title)</title></head><body>\(body)</body></html>"
        try html.write(to: pageDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func openRequest(_ id: String, pane: String? = nil, navigation: Bool = false) -> String {
        let file = pageDir.appendingPathComponent("a.html").path
        let paneArg = pane.map { #","pane":"\#($0)""# } ?? ""
        let navigationArg = navigation ? #","navigation":true"# : ""
        return #"{"cmd":"session.overlay.open","target":"\#(id)","args":{"html":"\#(file)","cwd":"\#(pageDir.path)"\#(paneArg)\#(navigationArg)}}"#
    }

    private func sessionTreeNode(_ id: String) -> [String: Any]? {
        guard let tree = try? sendCommand(#"{"cmd":"tree"}"#),
              let result = tree["result"] as? [String: Any], let root = result["tree"] as? [String: Any],
              let workspaces = root["workspaces"] as? [[String: Any]] else { return nil }
        return workspaces.flatMap { $0["sessions"] as? [[String: Any]] ?? [] }
            .first { ($0["id"] as? String)?.lowercased() == id.lowercased() }
    }

    private func pollPage(id: String, timeout: TimeInterval = 10, _ matches: @escaping ([String: Any]) -> Bool) -> Bool {
        poll(until: (self.sessionTreeNode(id)?["htmlOverlays"] as? [[String: Any]])?.contains(where: matches) == true,
             timeout: timeout)
    }

    private func pollOverlay(id: String, expected: Bool) -> Bool {
        poll(until: (self.sessionTreeNode(id)?["overlay"] as? Bool ?? false) == expected, timeout: 10)
    }

    private func pollPaneOverlays(id: String, expected: [String]) -> Bool {
        poll(until: (self.sessionTreeNode(id)?["paneOverlays"] as? [String] ?? []) == expected, timeout: 10)
    }
}
