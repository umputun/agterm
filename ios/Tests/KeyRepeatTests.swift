import Testing
@testable import agterm

@MainActor
struct KeyRepeatTests {
    final class Box {
        var keys: [PaneKey] = []
        var pauses: [Duration] = []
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
}
