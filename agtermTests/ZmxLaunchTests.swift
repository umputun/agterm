import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ZmxLaunchTests: XCTestCase {
    func testALiveLaunchWrapsALocalSessionButNeverARemoteOne() {
        let local = Session(initialCwd: "/tmp")
        let remote = Session(initialCwd: "/tmp", remoteHost: "buildbox")

        XCTAssertTrue(ZmxLaunch.wrapsLocally(mode: .live, session: local))
        // a wrapper would keep the ssh alive inside a surviving daemon after a window close
        XCTAssertFalse(ZmxLaunch.wrapsLocally(mode: .live, session: remote))
    }
}
