import Foundation
import Testing
@testable import agtermCore

@MainActor
struct SessionOverlayVisibilityTests {
    enum Occupant: CaseIterable { case empty, fullProgram, floatingProgram, page, hud }

    @Test func focusRoutingSkipsHiddenCoversAndLandsOnThePane() {
        let session = Session(initialCwd: "/tmp")
        let primary = SpySurface()
        let program = SpySurface()
        let paneProgram = SpySurface()
        session.surface = primary
        session.overlayActive = true
        session.overlaySurface = program
        session.setPaneOverlay(PaneOverlay(command: "htop"), pane: .left)
        session.setPaneOverlaySurface(paneProgram, pane: .left)
        #expect(session.topmostSurface === program)

        session.setOverlayHidden(true, slot: nil)
        #expect(session.topmostSurface === paneProgram)
        #expect(session.focusedOverlayPane == .left)
        #expect(session.focusTarget(wantSplit: false) === paneProgram)

        session.setOverlayHidden(true, slot: .left)
        #expect(session.topmostSurface === primary)
        #expect(session.focusedOverlayPane == nil)
        #expect(session.focusTarget(wantSplit: false) === primary)
    }

    @Test func aHiddenPageNeitherTakesTheKeysNorHidesTheTerminalFromFontCommands() {
        let session = Session(initialCwd: "/tmp")
        session.hasSplit = true
        session.overlayActive = true
        session.htmlOverlay = HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil))
        session.setPaneOverlay(PaneOverlay(html: HtmlOverlay(source: .file(path: "/tmp/q.html", grantRoot: nil))), pane: .right)
        #expect(session.topmostHtmlOverlay != nil)
        #expect(session.htmlHidesTerminal(.left))

        session.setOverlayHidden(true, slot: nil)
        session.setOverlayHidden(true, slot: .right)

        #expect(session.topmostHtmlOverlay == nil)
        #expect(!session.htmlHidesTerminal(.left))
        #expect(!session.htmlHidesTerminal(.right))
        #expect(session.htmlCovers(nil))
    }
}
