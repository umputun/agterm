import agtermCore
import XCTest
@testable import agterm

/// `NSTrackingArea` does not retain its owner, so a probe that leaves the window without handing its area
/// back leaves the split messaging a freed view on the next mouse move.
@MainActor
final class SplitRatioAccessorTests: XCTestCase {
    private var window: NSWindow!
    private var split: RecordingSplit!
    private var session: Session!
    private var probe: SplitRatioAccessor.SplitProbeView!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            split = RecordingSplit(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
            split.isVertical = true
            split.addArrangedSubview(NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200)))
            split.addArrangedSubview(NSView(frame: NSRect(x: 201, y: 0, width: 199, height: 200)))
            window.contentView?.addSubview(split)
            session = Session(initialCwd: NSTemporaryDirectory())
            probe = SplitRatioAccessor.SplitProbeView(session: session)
            probe.primaryButtonDown = { false }
            split.arrangedSubviews[0].addSubview(probe)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            probe = nil
            session = nil
            split = nil
            window.orderOut(nil)
            window = nil
        }
        try await super.tearDown()
    }

    private func trackingAreasOwnedByProbe() -> Int {
        split.trackingAreas.filter { $0.owner as AnyObject? === probe }.count
    }

    func testHandsTheTrackingAreaBackWhenLeavingTheWindow() {
        probe.layout()
        probe.removeFromSuperview()
        XCTAssertEqual(trackingAreasOwnedByProbe(), 0)
    }

    func testAResizeOutsideADragDoesNotChangeTheStoredRatio() {
        session.splitRatio = 0.5
        probe.layout()
        offsetDivider(to: 320)
        NotificationCenter.default.post(name: NSSplitView.didResizeSubviewsNotification, object: split)

        XCTAssertEqual(session.splitRatio ?? -1, 0.5, accuracy: 0.001)
    }

    /// Resume after the blocks already on the main queue, so a re-apply deferred by one turn has run.
    private func runloopTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Resize the split and leave its primary pane at zero width, as SwiftUI's `HSplitView` does after one
    /// large shrink. `setPosition` posts the resize notification, so this is the first one at the new width.
    private func resizeCollapsingThePrimaryPane(toWidth width: CGFloat) {
        split.setFrameSize(NSSize(width: width, height: 200))
        split.setPosition(0, ofDividerAt: 0)
    }

    // pins #691 with a simulated collapse: a bare NSSplitView stays proportional by itself
    func testAnAxisLengthChangeReappliesAnEvenRatio() async { await assertResizeCyclesReapply(ratio: 0.5) }

    private func assertResizeCyclesReapply(ratio: Double) async {
        // the split's first layout pass resets the divider, so it runs before the probe attaches
        probe.removeFromSuperview()
        session.splitRatio = ratio
        split.layoutSubtreeIfNeeded()
        split.arrangedSubviews[0].addSubview(probe)
        probe.layout()
        XCTAssertEqual(leftWidth(), 400 * ratio, accuracy: 1)

        for width: CGFloat in [200, 400, 200] {
            resizeCollapsingThePrimaryPane(toWidth: width)
            await runloopTurn()
            XCTAssertEqual(leftWidth(), width * ratio, accuracy: 1, "at width \(width)")
            XCTAssertEqual(session.splitRatio ?? -1, ratio, accuracy: 0.001)
        }
    }

    func testADragAfterAWindowResizeIsStillCaptured() async throws {
        session.splitRatio = 0.5
        probe.layout()
        split.setFrameSize(NSSize(width: 300, height: 200))
        split.layoutSubtreeIfNeeded()
        probe.layout()
        await runloopTurn()
        XCTAssertEqual(leftWidth(), 150, accuracy: 1)

        _ = try press(atX: try dividerX(), count: 1)
        probe.primaryButtonDown = { true }
        split.setPosition(240, ofDividerAt: 0)
        await runloopTurn()

        XCTAssertEqual(session.splitRatio ?? -1, 0.8, accuracy: 0.004)
        XCTAssertEqual(leftWidth(), 240, accuracy: 1)
    }

    private func press(atX x: CGFloat, count: Int, y: CGFloat = 100, windowNumber: Int? = nil) throws -> Bool {
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: y),
                                                     modifierFlags: [], timestamp: 0,
                                                     windowNumber: windowNumber ?? window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: count, pressure: 1))
        return probe.consumes(event)
    }

    private func dividerX() throws -> CGFloat {
        try XCTUnwrap(split.arrangedSubviews.first).frame.maxX + split.dividerThickness / 2
    }

    private func doubleClickDivider() throws -> Bool {
        _ = try press(atX: dividerX(), count: 1)
        return try press(atX: dividerX(), count: 2)
    }

    private func leftWidth() -> CGFloat { split.arrangedSubviews[0].frame.width }

    /// Off-center starting point for the gesture, standing in for a user's drag.
    private func offsetDivider(to position: CGFloat) {
        split.setPosition(position, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()
        probe.layout()
    }

    func testLeavesDividerClicksAloneWhileOffScreen() throws {
        probe.layout()
        offsetDivider(to: 300)
        probe.deckVisible = false
        XCTAssertFalse(try doubleClickDivider())
        XCTAssertEqual(leftWidth(), 300, accuracy: 1)
    }

    /// The monitor is shared by every split in the app, so a probe must decline an event that did not come
    /// from its own split's window.
    func testDeclinesAnEventFromAnotherWindow() throws {
        probe.layout()
        offsetDivider(to: 300)
        XCTAssertFalse(try press(atX: dividerX(), count: 1, windowNumber: 0))
        XCTAssertFalse(try press(atX: dividerX(), count: 2, windowNumber: 0))
        XCTAssertEqual(leftWidth(), 300, accuracy: 1)
    }
}

/// An `NSSplitView` that records the divider rects AppKit's own `resetCursorRects` registers.
private final class RecordingSplit: NSSplitView {
    private(set) var dividerRects: [NSRect] = []

    override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
        if !rect.isEmpty { dividerRects.append(rect) }
        super.addCursorRect(rect, cursor: cursor)
    }

    /// Rebuilds the window's cursor rects and returns what this split registered in that pass.
    func rebuildCursorRects() -> [NSRect] {
        dividerRects = []
        window?.resetCursorRects()
        return dividerRects
    }
}
