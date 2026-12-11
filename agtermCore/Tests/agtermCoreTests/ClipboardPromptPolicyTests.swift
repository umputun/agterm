import Testing
@testable import agtermCore

struct ClipboardPromptPolicyTests {
    @Test func directionsAreIndependent() {
        var policy = ClipboardPromptPolicy()
        policy.remember(.read, allow: true)
        #expect(policy.decision(for: .read) == .allow)
        #expect(policy.decision(for: .write) == .prompt)
    }

    @Test func rememberingWriteLeavesReadPrompting() {
        var policy = ClipboardPromptPolicy()
        policy.remember(.write, allow: false)
        #expect(policy.decision(for: .write) == .deny)
        #expect(policy.decision(for: .read) == .prompt)
    }
}
