import Testing
@testable import agtermCore

struct InputSourceLockTests {
    static let us = "com.apple.keylayout.US"
    static let ru = "com.apple.keylayout.Russian-Phonetic"
    static let enabled: Set<String> = [us, ru]

    @Test func losingTerminalFocusRestoresTheEarlierSourceOnce() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.us) == Self.ru)
        #expect(lock.baseline == nil)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.ru) == nil)
    }

    @Test func switchOnFocusLeavesAManualSwitchAloneAndRestoresTheEarlierSourceOnLeave() {
        var lock = Self.switchOnFocus()
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.us) == nil)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == nil)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.us) == nil)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.us) == Self.ru)
        #expect(lock.baseline == nil)
        #expect(lock.engagedTarget == nil)
    }

    private static func switchOnFocus() -> InputSourceLock {
        var lock = InputSourceLock()
        lock.mode = .switchOnFocus
        return lock
    }
}
