import Testing
@testable import agterm

@MainActor
struct KeyRepeatTests {
    final class Box {
        var keys: [PaneKey] = []
        var pauses: [Duration] = []
    }

    @Test func aPressSendsOnceAndRepeatedUpdatesOfTheSameKeySendNothingMore() {
        let box = Box()
        let keys = KeyRepeat(send: { box.keys.append($0) }, pause: { _ in try await Task.sleep(for: .seconds(60)) })

        keys.press(.right)
        keys.press(.right)
        keys.press(.up)
        keys.release(.up)

        #expect(box.keys == [.right, .up])
        #expect(keys.held == nil)
    }

    @Test func holdingRepeatsAfterTheDelayUntilTheRepeatStops() async {
        let box = Box()
        let keys = KeyRepeat(send: { box.keys.append($0) }, pause: { duration in
            box.pauses.append(duration)
            if box.pauses.count > 3 { throw CancellationError() }
        })

        keys.press(.down)
        await keys.repeating?.value

        #expect(box.keys == [.down, .down, .down, .down])
        #expect(box.pauses == [KeyRepeat.delay, KeyRepeat.interval, KeyRepeat.interval, KeyRepeat.interval])
    }

    @Test func inputClosingDuringAHoldEndsItSoReopeningSendsNothing() async {
        let box = Box()
        var open = true
        let keys = KeyRepeat(send: { box.keys.append($0) }, isOpen: { open }, pause: { _ in
            box.pauses.append(.zero)
            open = false
        })

        keys.press(.down)
        await keys.repeating?.value
        open = true
        await Task.yield()

        #expect(box.keys == [.down])
        #expect(box.pauses.count == 1)
        #expect(keys.held == nil)
    }

    @Test func aPressWhileInputIsClosedSendsNothing() {
        let box = Box()
        let keys = KeyRepeat(send: { box.keys.append($0) }, isOpen: { false })

        keys.press(.right)

        #expect(box.keys.isEmpty)
        #expect(keys.repeating == nil)
        #expect(keys.held == nil)
    }

    @Test func liftingTheFingerStopsTheRepeat() async {
        let box = Box()
        let keys = KeyRepeat(send: { box.keys.append($0) }, pause: { try await Task.sleep(for: $0) })

        keys.press(.left)
        keys.release(.left)
        await keys.repeating?.value

        #expect(box.keys == [.left])
    }

    @Test func liftingAKeyAnotherFingerTookOverLeavesThatOneRepeating() {
        let box = Box()
        let keys = KeyRepeat(send: { box.keys.append($0) }, pause: { _ in try await Task.sleep(for: .seconds(60)) })

        keys.press(.left)
        keys.press(.right)
        keys.release(.left)

        #expect(keys.held == .right)
        #expect(keys.repeating?.isCancelled == false)
    }
}
