import Foundation
import Testing
@testable import agtermCore

struct KeybindMatcherTests {
    private let ctrlA = Chord(mods: .control, key: "a")
    private let b = Chord(mods: [], key: "b")
    private let c = Chord(mods: [], key: "c")
    private let cmdShiftU = Chord(mods: [.command, .shift], key: "u")

    @Test func wrongSecondChordResetsAndUnmatches() {
        let target = KeybindTarget.command(UUID())
        var matcher = KeybindMatcher([([ctrlA, b], target)])
        #expect(matcher.advance(ctrlA) == .armed)
        #expect(matcher.advance(c) == .unmatched)
        #expect(!matcher.isArmed)
        #expect(matcher.advance(ctrlA) == .armed)
    }

    @Test func keyOutsideTheRepeatWindowIsMatchedAfresh() {
        let next = KeybindTarget.builtin(.nextSession)
        let simple = KeybindTarget.command(UUID())
        var matcher = KeybindMatcher([([ctrlA, b], next), ([cmdShiftU], simple)], repeating: [next])
        _ = matcher.advance(ctrlA)
        #expect(matcher.advance(b) == .fired(next, viaLeader: true))
        #expect(matcher.advance(b) == .fired(next, viaLeader: true))
        #expect(matcher.advance(cmdShiftU) == .fired(simple, viaLeader: false))
        #expect(matcher.advance(b) == .unmatched)

        _ = matcher.advance(ctrlA)
        _ = matcher.advance(b)
        #expect(matcher.advance(ctrlA) == .armed, "a leader inside the window starts a new sequence")
    }
}
