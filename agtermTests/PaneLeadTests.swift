import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class PaneLeadTests: XCTestCase {
    private lazy var presses = KeyboardMonitor.Presses()
    private var panes: [UUID] = []
    private var reattached: [(view: GhosttySurfaceView, claim: Bool)] = []

    override func setUp() async throws {
        try await super.setUp()
        PaneLead.reattach = { [unowned self] view, claim in reattached.append((view, claim)) }
    }

    override func tearDown() async throws {
        panes.forEach(ZmxLeadBook.shared.forget)
        PaneLead.reattach = nil
        PaneLead.roleChanged = nil
        panes.forEach(RemoteReconnectBook.shared.cancel)
        PaneLead.waitToReconnect = nil
        try await super.tearDown()
    }

    private func pane(nonce: String = "n") -> (GhosttySurfaceView, UUID) {
        let identity = UUID()
        panes.append(identity)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                      env: ["AGTERM_PANE_ID": identity.uuidString], backedByZmx: true)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: nonce, claim: true), pane: identity)
        return (view, identity)
    }

    private func notice(_ body: String) throws -> ZmxLeadNotice {
        try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;" + body))
    }

    private func key(_ type: NSEvent.EventType, code: UInt16, repeating: Bool = false,
                     flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: "a",
                                       charactersIgnoringModifiers: "a", isARepeat: repeating, keyCode: code))
    }

    func testAnUnownedSessionIsReattachedWithoutTheClaim() throws {
        let (view, _) = pane()

        PaneLead.report(try notice("n:unowned:3"), from: view)

        XCTAssertEqual(reattached.map(\.claim), [false],
                       "so it cannot take a lead someone claimed while it was on its way")
        XCTAssertTrue(reattached.first?.view === view)
    }

    func testAReportFromAReplacedOrForgedAttachmentIsDropped() throws {
        let (view, _) = pane(nonce: "current")

        PaneLead.report(try notice("previous:unowned:9"), from: view)

        XCTAssertFalse(view.leadCovered)
        XCTAssertTrue(reattached.isEmpty)
    }

    func testTheFirstKeyOnACoveredPaneTakesTheLeadAndIsSwallowedUntilReleased() throws {
        let (view, identity) = pane()
        PaneLead.report(try notice("n:follower:1"), from: view)

        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0), in: view))
        XCTAssertEqual(reattached.map(\.claim), [true])

        // the app's re-attach starts a fresh attachment, covered until its first report
        let fresh = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                       env: ["AGTERM_PANE_ID": identity.uuidString], backedByZmx: true)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "fresh", claim: true), pane: identity, reattaching: true)
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 1), in: fresh), "typed while taking over is not replayed")
        XCTAssertEqual(reattached.count, 1, "and asks for no second attach")

        PaneLead.report(try notice("fresh:leader:2"), from: fresh)
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0, repeating: true), in: fresh))
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyUp, code: 0), in: fresh))
        XCTAssertFalse(presses.consumesTerminalEvent(try key(.keyDown, code: 0), in: fresh), "the next press is the program's")
        XCTAssertFalse(presses.consumesTerminalEvent(try key(.keyUp, code: 0), in: fresh))
    }

    func testAKeyOnAReconnectThatClaimsNothingTakesTheLeadOnItsFirstReport() throws {
        let identity = UUID()
        panes.append(identity)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                      env: ["AGTERM_PANE_ID": identity.uuidString], backedByZmx: true)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: false), pane: identity, reattaching: true)

        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0), in: view))
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0, repeating: true), in: view))
        XCTAssertTrue(reattached.isEmpty, "the reattach on its way is not replaced")

        PaneLead.report(try notice("n:follower:1"), from: view)
        XCTAssertEqual(reattached.map(\.claim), [true])
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyUp, code: 0), in: view), "the press stays swallowed until released")
    }

    func testARetryKeyStillHeldThroughTheSwapCannotTakeTheLead() throws {
        let (view, identity) = pane()
        let book = RemoteReconnectBook.shared
        book.wait(pane: identity, session: UUID(), host: "mini", cover: true, now: Date())
        _ = book.due(now: Date())
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0), in: view), "pressed while a probe already runs")
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0, repeating: true), in: view))

        // the host answered: the fresh attach is covered and then reports as a follower
        _ = book.finished(pane: identity, ok: true, now: Date())
        let fresh = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                       env: ["AGTERM_PANE_ID": identity.uuidString], backedByZmx: true)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "fresh", claim: false), pane: identity, reattaching: true)
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0, repeating: true), in: fresh))
        PaneLead.report(try notice("fresh:follower:2"), from: fresh)
        XCTAssertTrue(fresh.leadCovered)

        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0, repeating: true), in: fresh))
        XCTAssertTrue(reattached.isEmpty, "a held retry key never claims the lead")
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyUp, code: 0), in: fresh))
        XCTAssertTrue(presses.consumesTerminalEvent(try key(.keyDown, code: 0), in: fresh), "a fresh press is the takeover the cover asks for")
        XCTAssertEqual(reattached.map(\.claim), [true])
    }
}
