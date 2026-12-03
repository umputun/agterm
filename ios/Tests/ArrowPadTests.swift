import CoreGraphics
import Testing
@testable import agterm

@MainActor
struct ArrowPadTests {
    final class Box {
        var keys: [PaneKey] = []
        var pauses: [Duration] = []
    }

    @Test(arguments: [(CGSize(width: 5, height: -8), nil), (CGSize(width: 20, height: 3), PaneKey.right),
                      (CGSize(width: -20, height: 15), .left), (CGSize(width: 4, height: -30), .up), (CGSize(width: -9, height: 14), .down)])
    func theDominantAxisPastTheThresholdPicksTheArrow(translation: CGSize, key: PaneKey?) {
        #expect(ArrowPad.direction(for: translation) == key)
    }

    @Test func aDragSendsEachNewDirectionOnceAndRestingSendsNothing() {
        let box = Box()
        let pad = ArrowPad(send: { box.keys.append($0) }, pause: { _ in try await Task.sleep(for: .seconds(60)) })

        pad.drag(CGSize(width: 3, height: 0))
        pad.drag(CGSize(width: 20, height: 0))
        pad.drag(CGSize(width: 40, height: 5))
        pad.drag(CGSize(width: 2, height: 0))
        pad.drag(CGSize(width: 0, height: -20))
        pad.end()

        #expect(box.keys == [.right, .up])
        #expect(pad.direction == nil)
    }

    @Test func holdingRepeatsAfterTheDelayUntilTheRepeatStops() async {
        let box = Box()
        let pad = ArrowPad(send: { box.keys.append($0) }, pause: { duration in
            box.pauses.append(duration)
            if box.pauses.count > 3 { throw CancellationError() }
        })

        pad.drag(CGSize(width: 0, height: 30))
        await pad.repeating?.value

        #expect(box.keys == [.down, .down, .down, .down])
        #expect(box.pauses == [ArrowPad.delay, ArrowPad.interval, ArrowPad.interval, ArrowPad.interval])
    }

    @Test func inputClosingDuringAHoldEndsItSoReopeningSendsNothing() async {
        let box = Box()
        var open = true
        let pad = ArrowPad(send: { box.keys.append($0) }, isOpen: { open }, pause: { _ in
            box.pauses.append(.zero)
            open = false
        })

        pad.drag(CGSize(width: 0, height: 30))
        await pad.repeating?.value
        open = true
        await Task.yield()

        #expect(box.keys == [.down])
        #expect(box.pauses.count == 1)
        #expect(pad.direction == nil)
    }

    @Test func aDragWhileInputIsClosedSendsNothing() {
        let box = Box()
        let pad = ArrowPad(send: { box.keys.append($0) }, isOpen: { false })

        pad.drag(CGSize(width: 30, height: 0))

        #expect(box.keys.isEmpty)
        #expect(pad.repeating == nil)
        #expect(pad.direction == nil)
    }

    @Test func liftingTheFingerStopsTheRepeat() async {
        let box = Box()
        let pad = ArrowPad(send: { box.keys.append($0) }, pause: { try await Task.sleep(for: $0) })

        pad.drag(CGSize(width: -30, height: 0))
        pad.end()
        await pad.repeating?.value

        #expect(box.keys == [.left])
    }

    @Test(arguments: [(PaneKey?.none, "arrow.up.and.down.and.arrow.left.and.right"), (.up, "arrow.up"), (.left, "arrow.left")])
    func theArrowKeyShowsTheDirectionHeld(direction: PaneKey?, symbol: String) {
        #expect(KeyRow.arrowSymbol(direction) == symbol)
    }
}
