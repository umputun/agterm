import XCTest
@testable import agterm
import agtermCore

@MainActor
final class RemotePortForwardTests: XCTestCase {
    private var launcher: FakeForwardLauncher!

    override func setUp() async throws {
        try await super.setUp()
        launcher = FakeForwardLauncher()
    }

    override func tearDown() async throws {
        launcher.processes.forEach { $0.terminate() }
        try await super.tearDown()
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), what)
    }

    func testAForwardWhoseChildKeepsStderrOpenReportsItsExitPromptlyAndIsReleased() throws {
        var reported: String?
        let started = Date()
        weak var released: (any RemoteForwardProcess)?
        try autoreleasepool {
            let process = try RemoteForwardProcessLauncher().launch(
                ["/bin/sh", "-c", "sleep 5 & echo 'kex_exchange_identification: Connection closed' >&2; exit 255"]) { reported = $0 }
            released = process
        }

        waitUntil("the exit is reported") { reported != nil }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(reported, "kex_exchange_identification: Connection closed\n")
        waitUntil("the process handle is released while the child still holds stderr") { released == nil }
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }
}
