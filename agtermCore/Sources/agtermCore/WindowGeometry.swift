/// Pure geometry clamps for the `window.resize`/`window.move` control commands. Host-free —
/// `WindowRegistry` (the only place with the live `NSWindow` and its `NSScreen`) supplies the actual
/// display bounds and window min/size, this just does the unit-testable arithmetic. The plain
/// `Double`-backed `Size`/`Point`/`Rect` are deliberate, NOT `CGSize`/`CGPoint`/`CGRect`: a CoreGraphics
/// member reference (e.g. `CGSize.width`) in Foundation-only `agtermCore` serializes as an unresolvable
/// cross-reference that crashes the release whole-module-optimizer's SIL deserializer (Xcode 26.5). The
/// app target converts to/from CG at the `WindowRegistry` call site, where CoreGraphics is in scope.
public enum WindowGeometry {
    /// A width/height pair in points.
    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    /// An x/y point in points.
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// An origin + size rectangle in points.
    public struct Rect: Equatable, Sendable {
        public var origin: Point
        public var size: Size
        public init(origin: Point, size: Size) {
            self.origin = origin
            self.size = size
        }
    }

    /// Minimum visible strip (points) kept on the target display when clamping an origin, so a window
    /// pushed off-screen still exposes enough of itself to grab and drag back.
    public static let visibleMargin: Double = 80

    /// Clamps each dimension of `requested` into `[min, max]`: an oversized request shrinks to `max`,
    /// an undersized one grows to `min`, an in-range one is returned unchanged.
    public static func clampSize(_ requested: Size, min: Size, max: Size) -> Size {
        Size(width: clamp(requested.width, min.width, max.width),
             height: clamp(requested.height, min.height, max.height))
    }

    /// Clamps a window's origin so the window rect (`[origin, origin + windowSize]`) keeps at least
    /// `visibleMargin` points overlapping `displayFrame` in each axis — a window dragged off-screen keeps
    /// a grabbable strip visible, its right edge never left of `minX + margin` nor its left edge right of
    /// `maxX - margin`. An already-on-screen origin is returned unchanged. Coordinate-system agnostic:
    /// `requested`, `windowSize` and `displayFrame` must share one space (the caller uses AppKit y-up).
    public static func clampOrigin(_ requested: Point, windowSize: Size, displayFrame: Rect) -> Point {
        let displayMinX = displayFrame.origin.x
        let displayMaxX = displayFrame.origin.x + displayFrame.size.width
        let displayMinY = displayFrame.origin.y
        let displayMaxY = displayFrame.origin.y + displayFrame.size.height
        let minX = displayMinX + visibleMargin - windowSize.width
        let maxX = displayMaxX - visibleMargin
        let minY = displayMinY + visibleMargin - windowSize.height
        let maxY = displayMaxY - visibleMargin
        return Point(x: clamp(requested.x, minX, maxX), y: clamp(requested.y, minY, maxY))
    }

    /// Returns the display frame with the largest overlap with `frame`, or nil when `frame` overlaps no
    /// current display. The app restore path uses nil as the disconnected-display signal and falls back to
    /// the window/main screen instead of trusting stale coordinates.
    public static func bestDisplayIndex(for frame: Rect, among displayFrames: [Rect]) -> Int? {
        var bestIndex: Int?
        var bestArea = 0.0
        for (index, displayFrame) in displayFrames.enumerated() {
            let area = intersectionArea(frame, displayFrame)
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        return bestArea > 0 ? bestIndex : nil
    }

    /// Constrains a saved window frame to a target display for automatic restore: shrink oversized frames
    /// to the display bounds, grow undersized frames to the window minimum, then fully contain the frame so
    /// a stale above-display coordinate can't restore with only the bottom strip visible and titlebar hidden.
    public static func constrain(frame: Rect, min minSize: Size, displayFrame: Rect) -> Rect {
        let size = clampSize(frame.size, min: minSize, max: displayFrame.size)
        let displayMinX = displayFrame.origin.x
        let displayMaxX = displayFrame.origin.x + displayFrame.size.width
        let displayMinY = displayFrame.origin.y
        let displayMaxY = displayFrame.origin.y + displayFrame.size.height
        let origin = Point(x: clamp(frame.origin.x, displayMinX, displayMaxX - size.width),
                           y: clamp(frame.origin.y, displayMinY, displayMaxY - size.height))
        return Rect(origin: origin, size: size)
    }

    // with separate Spaces the window server can move a menu near a display below away from its hit
    // targets; 35 pt kept the menu's transparent margin overlap at 40 pt and the menu in place (FB25948231).
    private static let popUpMenuBottomClearance: Double = 35

    /// popUpMenuTop returns the menu's top edge in y-up screen coordinates.
    public static func popUpMenuTop(anchorMinY: Double, anchorMaxY: Double, menuHeight: Double, screenMinY: Double) -> Double {
        let lowest = screenMinY + popUpMenuBottomClearance
        if anchorMinY - menuHeight >= lowest { return anchorMinY }
        return Swift.max(anchorMaxY, lowest) + menuHeight
    }

    /// Clamps `value` into `[lo, hi]`. If `lo > hi` (a degenerate range) the upper bound wins.
    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        Swift.min(Swift.max(value, lo), hi)
    }

    private static func intersectionArea(_ lhs: Rect, _ rhs: Rect) -> Double {
        let minX = Swift.max(lhs.origin.x, rhs.origin.x)
        let maxX = Swift.min(lhs.origin.x + lhs.size.width, rhs.origin.x + rhs.size.width)
        let minY = Swift.max(lhs.origin.y, rhs.origin.y)
        let maxY = Swift.min(lhs.origin.y + lhs.size.height, rhs.origin.y + rhs.size.height)
        return Swift.max(0, maxX - minX) * Swift.max(0, maxY - minY)
    }
}
