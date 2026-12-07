import AppKit
import XCTest
@testable import agterm

@MainActor
final class HeldQuestionKeyTests: XCTestCase {
    private var held: Set<UUID> = []
    private var handedBack: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        HeldQuestionKey.handBack = { [unowned self] _, pane in
            guard held.remove(pane) != nil else { return false }
            handedBack.append(pane)
            return true
        }
    }

    override func tearDown() async throws {
        HeldQuestionKey.handBack = nil
        try await super.tearDown()
    }

    private func pane() -> (GhosttySurfaceView, UUID) {
        let identity = UUID()
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": identity.uuidString])
        return (view, identity)
    }

    private func key(_ type: NSEvent.EventType, code: UInt16, repeating: Bool = false,
                     flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: "\u{1b}",
                                       charactersIgnoringModifiers: "\u{1b}", isARepeat: repeating, keyCode: code))
    }

    func testTheFirstKeyOnAHeldPaneHandsTheQuestionBackAndIsSwallowedUntilReleased() throws {
        let (view, identity) = pane()
        held.insert(identity)

        XCTAssertTrue(HeldQuestionKey.consumes(try key(.keyDown, code: 53), in: view))
        XCTAssertEqual(handedBack, [identity])
        XCTAssertTrue(HeldQuestionKey.consumes(try key(.keyDown, code: 53, repeating: true), in: view))
        XCTAssertTrue(HeldQuestionKey.consumes(try key(.keyUp, code: 53), in: view))
        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyDown, code: 53), in: view), "the next press is the program's")
        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyUp, code: 53), in: view))
        XCTAssertEqual(handedBack, [identity])
    }

    func testAPaneHoldingNoQuestionKeepsItsKeys() throws {
        let (view, _) = pane()
        held.insert(UUID())

        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyDown, code: 53), in: view))
        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyUp, code: 53), in: view))
        XCTAssertTrue(handedBack.isEmpty)
    }

    func testACommandChordStaysTheAppsAndLeavesTheQuestionHeld() throws {
        let (view, identity) = pane()
        held.insert(identity)

        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyDown, code: 9, flags: .command), in: view))
        XCTAssertTrue(handedBack.isEmpty)
        XCTAssertEqual(held, [identity])
    }

    func testAReleaseThatWentElsewhereDoesNotSwallowTheNextPress() throws {
        let (view, identity) = pane()
        held.insert(identity)
        XCTAssertTrue(HeldQuestionKey.consumes(try key(.keyDown, code: 53), in: view))

        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyDown, code: 53), in: view))
        XCTAssertFalse(HeldQuestionKey.consumes(try key(.keyUp, code: 53), in: view))
    }
}
