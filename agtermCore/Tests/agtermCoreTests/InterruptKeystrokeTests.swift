import Testing
@testable import agtermCore

struct InterruptKeystrokeTests {
    private static let cKey = InterruptKeystroke.cKeyCode      // 8, physical C
    private static let dvorakCKey: UInt16 = 34                 // where the C letter sits on Dvorak

    @Test func bareControlCInterrupts() {
        #expect(InterruptKeystroke.isInterrupt(keyCode: Self.cKey, character: "c", modifiers: [.control]))
        // dvorak: the C letter is a different physical key, caught by the character check
        #expect(InterruptKeystroke.isInterrupt(keyCode: Self.dvorakCKey, character: "c", modifiers: [.control]))
        // cyrillic: the physical C key produces "с" (U+0441), caught by the keyCode fallback
        #expect(InterruptKeystroke.isInterrupt(keyCode: Self.cKey, character: "с", modifiers: [.control]))
        // no base char available: trust the physical key position
        #expect(InterruptKeystroke.isInterrupt(keyCode: Self.cKey, character: nil, modifiers: [.control]))
    }
}
