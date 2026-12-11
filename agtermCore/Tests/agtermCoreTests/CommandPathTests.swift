import Foundation
import Testing
@testable import agtermCore

struct CommandPathTests {
    private let launchd = "/usr/bin:/bin:/usr/sbin:/sbin"

    @Test func widenedPutsBundledCLIFirstAndStandardDirsLast() {
        let path = CommandPath.widened(launchd, bundledCLIDirectory: "/App.app/Contents/MacOS")
        #expect(path == "/App.app/Contents/MacOS:\(launchd):/usr/local/bin:/opt/homebrew/bin")
    }
}
