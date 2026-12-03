import Testing
@testable import agtermCore

struct InputSourceLockTests {
    static let us = "com.apple.keylayout.US"
    static let ru = "com.apple.keylayout.Russian-Phonetic"
    static let enabled: Set<String> = [us, ru]

    @Test func engagingSelectsTheTargetAndRemembersTheEarlierSource() {
        var lock = InputSourceLock()
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
        #expect(lock.baseline == Self.ru)
    }

    @Test func aManualSwitchWhileEngagedIsSwitchedBackAndTheBaselineKept() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.us) == nil)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
        #expect(lock.baseline == Self.ru)
    }

    @Test func losingTerminalFocusRestoresTheEarlierSourceOnce() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.us) == Self.ru)
        #expect(lock.baseline == nil)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.ru) == nil)
    }

    @Test func engagingOnTheTargetItselfSelectsNothingEitherWay() {
        var lock = InputSourceLock()
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.us) == nil)
        #expect(lock.baseline == Self.us)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.us) == nil)
    }

    @Test func turningTheSettingOffWhileEngagedRestores() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: nil, enabled: Self.enabled, current: Self.us) == Self.ru)
        #expect(lock.baseline == nil)
    }

    @Test func changingTheTargetWhileEngagedKeepsTheOriginalBaseline() {
        let de = "com.apple.keylayout.German"
        var lock = InputSourceLock()
        let enabled = Self.enabled.union([de])
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: de, enabled: enabled, current: Self.us) == de)
        #expect(lock.baseline == Self.ru)
    }

    @Test func aTargetMacOSCannotSelectEngagesNothing() {
        var lock = InputSourceLock()
        #expect(lock.reconcile(terminalFocused: true, target: "com.apple.keylayout.German", enabled: Self.enabled,
                               current: Self.ru) == nil)
        #expect(lock.baseline == nil)
    }

    @Test func aTargetDisabledWhileEngagedReleasesTheOverride() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: [Self.ru], current: Self.us) == Self.ru)
        #expect(lock.baseline == nil)
    }

    @Test func aRefusedSelectionLeavesNothingToRestore() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        lock.selectionFailed()
        #expect(lock.release(current: Self.ru) == nil)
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

    @Test func switchOnFocusSelectsTheTargetAgainOnTheNextEntry() {
        var lock = Self.switchOnFocus()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        _ = lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.us)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
    }

    @Test func switchOnFocusEnteringOnTheTargetRestoresItAfterAManualSwitch() {
        var lock = Self.switchOnFocus()
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.us) == nil)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == nil)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
    }

    @Test func switchOnFocusAppliesATargetChangeAtOnceAndKeepsTheBaseline() {
        let de = "com.apple.keylayout.German"
        var lock = Self.switchOnFocus()
        let enabled = Self.enabled.union([de])
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: de, enabled: enabled, current: Self.us) == de)
        #expect(lock.baseline == Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: de, enabled: enabled, current: Self.us) == nil)
    }

    @Test func changingTheModeWhileEngagedTakesEffectOnTheNextSwitch() {
        var lock = Self.switchOnFocus()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == nil)
        lock.mode = .lock
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
        lock.mode = .switchOnFocus
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == nil)
        #expect(lock.baseline == Self.ru)
    }

    @Test func switchOnFocusTurnedOffWhileEngagedRestores() {
        var lock = Self.switchOnFocus()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        #expect(lock.reconcile(terminalFocused: true, target: nil, enabled: Self.enabled, current: Self.us) == Self.ru)
        #expect(lock.engagedTarget == nil)
    }

    @Test func switchOnFocusLeavesAManualSwitchAfterARefusedSelectionAndRestoresOnLeave() {
        var lock = Self.switchOnFocus()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        lock.selectionFailed()
        let de = "com.apple.keylayout.German"
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: de) == nil)
        #expect(lock.reconcile(terminalFocused: false, target: Self.us, enabled: Self.enabled, current: de) == Self.ru)
    }

    @Test func switchOnFocusRefusedThenOffThenTheSameTargetSelectsItAgain() {
        var lock = Self.switchOnFocus()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        lock.selectionFailed()
        #expect(lock.reconcile(terminalFocused: true, target: nil, enabled: Self.enabled, current: Self.ru) == nil)
        #expect(lock.engagedTarget == nil)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
    }

    @Test func switchOnFocusARefusedRetargetKeepsTheEarlierSourceOwed() {
        let de = "com.apple.keylayout.German"
        let fr = "com.apple.keylayout.French"
        var lock = Self.switchOnFocus()
        let enabled = Self.enabled.union([de, fr])
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: enabled, current: Self.ru)
        _ = lock.reconcile(terminalFocused: true, target: de, enabled: enabled, current: Self.us)
        #expect(lock.reconcile(terminalFocused: true, target: fr, enabled: enabled, current: de) == fr)
        lock.selectionFailed()
        #expect(lock.reconcile(terminalFocused: false, target: fr, enabled: enabled, current: de) == Self.ru)
    }

    @Test func aRefusedSelectionInLockModeRetriesOnTheNextChange() {
        var lock = InputSourceLock()
        _ = lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru)
        lock.selectionFailed()
        #expect(lock.engagedTarget == nil)
        #expect(lock.reconcile(terminalFocused: true, target: Self.us, enabled: Self.enabled, current: Self.ru) == Self.us)
    }

    private static func switchOnFocus() -> InputSourceLock {
        var lock = InputSourceLock()
        lock.mode = .switchOnFocus
        return lock
    }
}
