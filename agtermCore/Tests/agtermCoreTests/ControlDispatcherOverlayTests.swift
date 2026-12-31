import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherOverlayTests {
    @Test(arguments: [
        (ControlArgs(command: "cat", html: "/tmp/r.html"), OverlayHtmlError.commandAndHtml),
        (ControlArgs(wait: true, html: "/tmp/r.html"), OverlayHtmlError.waitWithHtml),
        (ControlArgs(cwd: "/tmp/a", html: "/tmp/b/r.html"), "session.overlay.open: html file is outside cwd"),
        (ControlArgs(cwd: "/tmp/r.html", html: "/tmp/r.html"), "session.overlay.open: cwd must be a directory containing the html file"),
        (ControlArgs(html: "r.html"), "session.overlay.open: html file must be an absolute path"),
        (ControlArgs(cwd: "/", html: "/tmp/r.html"), "session.overlay.open: cwd must not be / or the home directory"),
        (ControlArgs(cwd: NSHomeDirectory(), html: NSHomeDirectory() + "/r.html"),
         "session.overlay.open: cwd must not be / or the home directory"),
        (ControlArgs(sizePercent: 50, pane: "left", html: "/tmp/r.html"), PaneOverlayError.sizePercentConflict),
        (ControlArgs(command: "cat", navigation: true), OverlayHtmlError.navigationWithoutPage),
        (ControlArgs(command: "cat", javascript: true), OverlayHtmlError.javascriptWithoutPage),
        (ControlArgs(command: "cat", chromeless: true), OverlayHtmlError.chromelessRequiresFile),
        (ControlArgs(command: "cat", javascript: true, acceptFiles: true), OverlayHtmlError.acceptFilesRequiresHtml),
        (ControlArgs(url: "http://localhost:5173/", javascript: true, acceptFiles: true), OverlayHtmlError.acceptFilesRequiresHtml),
        (ControlArgs(html: "/tmp/r.html", ctrlTab: true), OverlayHtmlError.ctrlTabRequiresJS),
        (ControlArgs(html: "/tmp/r.html", pageKeysFirst: true), OverlayHtmlError.pageKeysFirstRequiresJS),
        (ControlArgs(html: "/tmp/r.html", acceptFiles: true), OverlayHtmlError.acceptFilesRequiresJS),
        (ControlArgs(url: "http://example.com/", chromeless: true), OverlayHtmlError.chromelessRequiresLoopback),
        (ControlArgs(url: "http://127.0.0.2:8792/", chromeless: true), OverlayHtmlError.chromelessRequiresLoopback),
        (ControlArgs(navigation: true, url: "http://localhost:5173/", chromeless: true), OverlayHtmlError.chromelessWithNavigation),
        (ControlArgs(html: "/tmp/r.html", navigation: true, chromeless: true), OverlayHtmlError.chromelessWithNavigation),
        (ControlArgs(command: "cat", persistent: true), OverlayHtmlError.persistentRequiresURL),
        (ControlArgs(html: "/tmp/r.html", persistent: true), OverlayHtmlError.persistentRequiresURL),
        (ControlArgs(command: "cat", browse: true), OverlayHtmlError.browseRequiresURL),
        (ControlArgs(html: "/tmp/r.html", browse: true), OverlayHtmlError.browseRequiresURL),
        (ControlArgs(url: "http://localhost:5173/", chromeless: true, browse: true), OverlayHtmlError.chromelessWithBrowse),
        (ControlArgs(html: "/tmp/r.html", url: "http://localhost:5173/"), OverlayHtmlError.htmlAndURL),
        (ControlArgs(command: "cat", url: "http://localhost:5173/"), OverlayHtmlError.commandAndURL),
        (ControlArgs(wait: true, url: "http://localhost:5173/"), OverlayHtmlError.waitWithURL),
        (ControlArgs(cwd: "/tmp", url: "http://localhost:5173/"), OverlayHtmlError.cwdWithURL),
        (ControlArgs(url: "ftp://example.com/"), OverlayHtmlError.invalidURL),
        (ControlArgs(url: "localhost:5173"), OverlayHtmlError.invalidURL),
    ])
    func htmlOpenRejectsInvalidInputsBeforeCallingActions(_ args: ControlArgs, _ error: String) async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionOverlayOpen, target: "session", args: args))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }
}
