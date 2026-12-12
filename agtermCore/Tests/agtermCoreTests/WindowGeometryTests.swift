import Foundation
import Testing
@testable import agtermCore

struct WindowGeometryTests {
    private func expectSize(_ size: WindowGeometry.Size, _ width: Double, _ height: Double) {
        #expect(size.width == width)
        #expect(size.height == height)
    }

    private func expectPoint(_ point: WindowGeometry.Point, _ x: Double, _ y: Double) {
        #expect(point.x == x)
        #expect(point.y == y)
    }

    private func expectRect(_ rect: WindowGeometry.Rect, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        expectPoint(rect.origin, x, y)
        expectSize(rect.size, width, height)
    }

    private func display() -> WindowGeometry.Rect {
        WindowGeometry.Rect(origin: WindowGeometry.Point(x: 0, y: 0),
                            size: WindowGeometry.Size(width: 1920, height: 1080))
    }

    @Test func constrainFullyContainsFrameAboveDisplaySoTitlebarIsReachable() {
        let frame = WindowGeometry.Rect(origin: WindowGeometry.Point(x: 100, y: 5000),
                                        size: WindowGeometry.Size(width: 800, height: 600))
        let result = WindowGeometry.constrain(frame: frame,
                                              min: WindowGeometry.Size(width: 640, height: 400),
                                              displayFrame: display())

        expectRect(result, 100, 1080 - 600, 800, 600)
    }

    @Test(arguments: [
        (anchorMinY: 600.0, anchorMaxY: 622.0, screenMinY: 0.0, expected: 600.0),
        (anchorMinY: 986.0, anchorMaxY: 1008.0, screenMinY: 982.0, expected: 1017.0 + 44),
        (anchorMinY: 1030.0, anchorMaxY: 1052.0, screenMinY: 982.0, expected: 1052.0 + 44),
    ])
    func popUpMenuTopKeepsTheMenuClearOfTheScreenBottom(
        anchorMinY: Double, anchorMaxY: Double, screenMinY: Double, expected: Double
    ) {
        #expect(WindowGeometry.popUpMenuTop(anchorMinY: anchorMinY, anchorMaxY: anchorMaxY, menuHeight: 44,
                                            screenMinY: screenMinY) == expected)
    }
}
