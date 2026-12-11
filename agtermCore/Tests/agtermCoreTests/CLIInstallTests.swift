import Testing
@testable import agtermCore

struct CLIInstallTests {
    @Test func privilegedCommandQuotesSourceWithSpaces() {
        let cmd = CLIInstall.privilegedInstallCommand(source: "/My Apps/agterm.app/Contents/MacOS/agtermctl")
        #expect(cmd.contains("ln -sf '/My Apps/agterm.app/Contents/MacOS/agtermctl' '/usr/local/bin/agtermctl'"))
    }
}
