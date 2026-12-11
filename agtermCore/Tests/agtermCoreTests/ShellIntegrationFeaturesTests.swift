import Foundation
import Testing
@testable import agtermCore

struct ShellIntegrationFeaturesTests {
    private let sshFlags: Set<String> = ["ssh-env", "ssh-terminfo"]

    @Test func aResolvedSSHFlagIsForcedOffWhileEveryOtherFlagSurvives() {
        // defaults with no-cursor and ssh-terminfo, the reporter's config in #463
        let bits: UInt32 = 0b110100
        #expect(ShellIntegrationFeatures.overrideValue(resolvedBits: bits, disabled: sshFlags)
            == "no-cursor,no-sudo,title,no-ssh-env,no-ssh-terminfo,path")
    }
}
