import agtermCore
import Observation
import SwiftUI
import XCTest
@testable import agterm

@MainActor
final class PaneHostIdentityTests: XCTestCase {
    private final class InvalidationCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() {
            lock.withLock { count += 1 }
        }

        var value: Int {
            lock.withLock { count }
        }
    }

    private final class Surface: PaneRoleMutableSurface {
        let paneToken: String
        var isRealized = true

        init(_ paneToken: String) {
            self.paneToken = paneToken
        }

        func teardown() {}
        func promoteToPrimaryPane() {}
        func setPaneRole(_: SwappablePaneRole) {}
    }

    private struct Fixture {
        let directory: URL
        let store: AppStore
        let session: Session
        let primary: Surface
        let split: Surface
        let leftOverlay: Surface
        let rightOverlay: Surface
        let scratch: Surface
        let overlay: Surface
    }

    private func makeFixture() -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-pane-host-tests-\(UUID().uuidString)", isDirectory: true)
        let store = AppStore(persistence: PersistenceStore(directory: directory))
        let workspace = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: workspace.id, cwd: "/left")!
        let primary = Surface("primary")
        let split = Surface("split")
        let leftOverlay = Surface("overlay-left")
        let rightOverlay = Surface("overlay-right")
        let scratch = Surface("scratch")
        let overlay = Surface("overlay")
        session.createSplitTerminal()
        session.surface = primary
        session.splitSurface = split
        session.hasSplit = true
        session.scratchSurface = scratch
        session.overlaySurface = overlay
        return Fixture(directory: directory, store: store, session: session, primary: primary, split: split,
                       leftOverlay: leftOverlay, rightOverlay: rightOverlay, scratch: scratch, overlay: overlay)
    }

    private func token(_ surface: TerminalZoomSurface, in session: Session) -> String {
        PaneHostIdentity.token(for: surface, in: session)
    }

    func testLatePaneMountCannotClaimAnEmptyOrReopenedSlot() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let session = fixture.session
        session.isSplit = true
        let surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/usr/bin/true")
        defer { surface.teardown() }
        func mount(_ opening: PaneOverlayMount) {
            let terminal = TerminalView(session: session, surfaceKeyPath: opening.pane.surfaceSlot,
                                        makeSurface: { _ in surface }, paneOverlay: opening)
            let host = NSHostingView(rootView: terminal.frame(width: 0, height: 0))
            host.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
            host.layoutSubtreeIfNeeded()
        }

        XCTAssertNil(fixture.store.openPaneOverlay(session.id, pane: .left, command: "true"))
        let first = try XCTUnwrap(PaneOverlayMount(.left, in: session))
        let previous = token(.overlayLeft, in: session)

        XCTAssertTrue(fixture.store.closePaneOverlay(session.id, pane: .left))
        XCTAssertNil(PaneOverlayMount(.left, in: session))
        mount(first)
        XCTAssertNil(session.leftOverlaySurface)

        XCTAssertNil(fixture.store.openPaneOverlay(session.id, pane: .left, command: "true"))
        XCTAssertNotEqual(previous, token(.overlayLeft, in: session))
        mount(first)
        XCTAssertNil(session.leftOverlaySurface)
        mount(try XCTUnwrap(PaneOverlayMount(.left, in: session)))
        XCTAssertTrue(session.leftOverlaySurface === surface)
        XCTAssertFalse(surface.isRealized)
    }

    func testZoomHostInvalidationFiresWhenPanesSwap() {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        fixture.session.leftOverlay = PaneOverlay(command: "true")
        fixture.session.rightOverlay = PaneOverlay(command: "true")
        fixture.session.leftOverlaySurface = fixture.leftOverlay
        fixture.session.rightOverlaySurface = fixture.rightOverlay
        let right = token(.overlayRight, in: fixture.session)
        let overlayInvalidations = InvalidationCounter()
        withObservationTracking {
            _ = token(.overlayLeft, in: fixture.session)
        } onChange: {
            overlayInvalidations.increment()
        }
        let invalidations = InvalidationCounter()
        withObservationTracking {
            _ = token(.split, in: fixture.session)
        } onChange: {
            invalidations.increment()
        }

        fixture.session.oscTitle = "unrelated"
        XCTAssertEqual(invalidations.value, 0)
        let before = token(.split, in: fixture.session)
        XCTAssertNil(fixture.store.swapPanes(fixture.session.id))

        XCTAssertEqual(overlayInvalidations.value, 1)
        XCTAssertEqual(token(.overlayLeft, in: fixture.session), right)
        XCTAssertTrue(fixture.session.leftOverlaySurface === fixture.rightOverlay)
        XCTAssertEqual(invalidations.value, 1)
        XCTAssertNotEqual(token(.split, in: fixture.session), before)
    }
}
