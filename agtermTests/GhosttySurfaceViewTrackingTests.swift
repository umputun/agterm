import SwiftUI
import XCTest
@testable import agterm
@testable import agtermCore

/// Content view whose hit resolution the test supplies directly, standing in for the real window
/// hierarchy: `ownsPointer` only asks who owns a point, so the geometry that would produce the answer is
/// beside the point here.
private final class StubContentView: NSView {
    var hitResult: NSView?
    override func hitTest(_ point: NSPoint) -> NSView? { hitResult }
}

/// Pins the chrome-versus-surface split that keeps the resize cursor over the dividers (issue #324).
/// Returning true for chrome puts the flicker back; returning false for a sibling pane silences the
/// visible terminal's own cursor instead. Neither shows up in any other test. Also carries the surface's
/// other invisible contracts: the `viewOnly` refusal the dashboard and the HUD both rest on, the renderer
/// visibility gate, and the temp files teardown owns.
@MainActor
final class GhosttySurfaceViewTrackingTests: XCTestCase {
    private var window: NSWindow!
    private var content: StubContentView!
    private var surface: GhosttySurfaceView!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            content = StubContentView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
            window.contentView = content
            window.orderFront(nil)
            // both surfaces stay at their zero init frame, so `viewDidMoveToWindow` parks in
            // `pendingSurfaceCreation` instead of spawning a libghostty surface and a shell.
            surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
            content.addSubview(surface)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            surface.removeFromSuperview()
            surface = nil
            window.orderOut(nil)
            window = nil
            content = nil
        }
        try await super.tearDown()
    }

    // MARK: - view-only

    /// The HUD panel's passivity and the dashboard cell's both rest on THIS, not on `.allowsHitTesting`,
    /// which AppKit routes clicks past: a hit reaching `mouseDown` makes the surface first responder and
    /// takes every keystroke with it.
    func testViewOnlyRefusesBothHitsAndFirstResponder() {
        // detached and sized: `hitTest` needs a real frame, and no window means no libghostty surface
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        view.frame = NSRect(x: 0, y: 0, width: 120, height: 80)
        let inside = NSPoint(x: 40, y: 30)

        XCTAssertTrue(view.acceptsFirstResponder)
        XCTAssertNotNil(view.hitTest(inside))

        view.viewOnly = true

        XCTAssertFalse(view.acceptsFirstResponder)
        XCTAssertNil(view.hitTest(inside), "a view-only surface must let the click through instead of taking it")
    }

    // a window that was miniaturized, ordered out or hidden with the app kept its panes' swap chains
    func testAnOrderedOutWindowIsNotOnScreenAndOrderingItInRevealsThePane() async throws {
        surface.wantsLayer = true
        surface.layer?.contents = NSColor.red.cgColor
        XCTAssertTrue(surface.showsOnScreen)

        window.orderOut(nil)
        XCTAssertFalse(surface.showsOnScreen)
        try await waitUntil("the hide starts on order-out") { self.surface.rendererVisibilityTask != nil }

        window.orderFront(nil)
        XCTAssertTrue(surface.showsOnScreen)
        try await waitUntil("order-in cancels the hide") { self.surface.rendererVisibilityTask == nil }
        XCTAssertEqual(surface.layer?.needsDisplayOnBoundsChange, true)
    }

    func testHiddenJanitorSweepsWhileHiddenAndRetiresOnReveal() async throws {
        surface.wantsLayer = true
        surface.layer?.contents = NSColor.red.cgColor
        surface.rendererVisible = false
        surface.startHiddenJanitor(interval: 20_000_000)
        XCTAssertNotNil(surface.hiddenJanitorTask)
        try await waitUntil("retained frame swept") { self.surface.layer?.contents == nil }
        surface.rendererVisible = true
        try await waitUntil("janitor retires after reveal") { self.surface.hiddenJanitorTask == nil }
    }

    func testDeferredHideLandsAfterTheFirstPresent() async throws {
        surface.wantsLayer = true
        surface.deckOnScreen = false
        surface.updateRendererVisibility(
            delayHide: false, grace: 10_000_000_000, presentPoll: 10_000_000, presentTimeout: 5_000_000_000
        )
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNotNil(surface.rendererVisibilityTask)
        surface.layer?.contents = NSColor.red.cgColor
        try await waitUntil("hide lands after first present") { self.surface.rendererVisibilityTask == nil }
        XCTAssertEqual(surface.layer?.needsDisplayOnBoundsChange, false)
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 2, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out waiting for \(what)")
    }

    // MARK: - teardown

    /// The HUD's body file has no status to read, so deleting it IS the teardown — and it is also how a
    /// helper whose app never ran teardown learns to stop. Every path through `destroySurface` owes it.
    func testTeardownRemovesTheHudBodyFile() throws {
        let body = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agterm-hud-teardown-\(UUID().uuidString).txt")
        try "40 3 0 0\nworking\n".write(to: body, atomically: true, encoding: .utf8)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        view.hudBodyFile = body.path

        view.destroySurface()

        XCTAssertFalse(FileManager.default.fileExists(atPath: body.path),
                       "a torn-down hud surface must not leave its painter a file to keep reading")
        XCTAssertNil(view.hudBodyFile)
    }

    /// #443: libghostty's layer holds a display callback into the renderer `destroySurface` frees, so the
    /// next CoreAnimation display of that layer aborts the process on a corrupt lock.
    func testTeardownDropsTheLayerLibghosttyInstalled() {
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        let stale = CALayer()
        stale.contentsScale = 3
        view.layer = stale

        view.destroySurface()

        XCTAssertFalse(view.layer === stale, "a torn-down surface must not keep the layer libghostty installed")
        XCTAssertEqual(view.layer?.contentsScale, 3, "the replacement carries the last frame, so nothing blanks")
    }

    // MARK: - launch seed

    func testResolvingTheDeferredSeedRunsOnceAndLatchesTheValues() {
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        var resolves = 0
        view.launchSeed = LaunchSeedProvider(shouldPace: true) { _ in
            resolves += 1
            return LaunchSeed(command: nil, initialInput: "npm run dev\n", waitAfterCommand: false)
        }

        let first = view.resolveLaunchSeed()
        let second = view.resolveLaunchSeed()

        XCTAssertEqual(resolves, 1, "a retried creation must not consume the pending slots a second time")
        XCTAssertEqual(first, LaunchSeed(command: nil, initialInput: "npm run dev\n", waitAfterCommand: false))
        XCTAssertEqual(second, first)
        XCTAssertNil(view.launchSeed)
    }

    /// A provider holding its session strongly would close the `Session -> surface -> provider -> Session`
    /// cycle and leak every pane destroyed before it spawned.
    func testAViewDestroyedBeforeResolutionDeallocates() {
        let session = Session(initialCwd: "/tmp")
        weak var released: GhosttySurfaceView?
        autoreleasepool {
            let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
            view.session = session
            view.launchSeed = LaunchSeedProvider.pane(
                session: session, pane: .left, disposition: .ordinary,
                policy: .init(restoreEnabled: true, denylist: [], runningNames: nil))
            session.surface = view
            released = view
            session.surface = nil
        }

        XCTAssertNil(released)
    }

    // MARK: - spawn permit

    /// Every paced pane in these tests is DENIED its permit: a granted one at a real size would spawn the
    /// user's login shell inside the test host, which is why the granted side is driven through
    /// `requestSpawnPermit()` rather than through `createSurface()`.
    private func makeQueuedPane(size: NSSize = NSSize(width: 240, height: 160))
        -> (view: GhosttySurfaceView, pacer: SpawnPacer, key: UUID) {
        let pacer = SpawnPacer()
        let key = UUID()
        pacer.arm(order: [key], burst: [])
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        view.useSpawnPacer(pacer, key: key)
        view.launchSeed = LaunchSeedProvider(shouldPace: true) { _ in
            XCTFail("a queued pane must not consume its seed before the permit")
            return LaunchSeed(command: nil, initialInput: nil, waitAfterCommand: false)
        }
        view.setFrameSize(size)
        return (view, pacer, key)
    }

    private func assertStillQueued(_ view: GhosttySurfaceView, _ path: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(view.isRealized, "\(path) spawned a surface without a permit", file: file, line: line)
        XCTAssertTrue(view.awaitingSpawnPermit, "\(path) never reached the gate", file: file, line: line)
        XCTAssertNotNil(view.launchSeed, "\(path) consumed the pending slots before the permit",
                        file: file, line: line)
    }

    func testADeniedPaneCreatesNoSurfaceAndKeepsItsSeedArmed() {
        let paned = makeQueuedPane()

        paned.view.createSurface()

        assertStillQueued(paned.view, "updateNSView")
    }

    func testTheDisplayWakeRetryEntryPathReachesTheGate() async throws {
        let paned = makeQueuedPane()

        NotificationCenter.default.post(name: .agtermScreensDidWake, object: nil)

        try await waitUntil("the wake retry reaches the gate") { paned.view.awaitingSpawnPermit }
        assertStillQueued(paned.view, "retryCreationAfterWake")
    }

    func testTeardownLeavesTheQueueAndTheLaterGrantDoesNothing() {
        let paned = makeQueuedPane()
        paned.view.createSurface()

        paned.view.destroySurface()

        XCTAssertTrue(paned.pacer.isPassthrough, "a torn-down pane must not hold the rest of the queue")
        paned.view.unregisterDraggedTypes()
        paned.view.createSurface()
        XCTAssertTrue(paned.view.registeredDraggedTypes.isEmpty,
                      "a grant reaching a torn-down pane must not re-enter creation")
    }
}
