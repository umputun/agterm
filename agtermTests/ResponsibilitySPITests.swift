import Darwin
import XCTest
@testable import AgtermResponsibility

final class ResponsibilitySPITests: XCTestCase {
    func testDisclaimedChildIsItsOwnRootWhilePlainChildKeepsTheHostsRoot() throws {
        let api = try systemSPI()
        let baseline = try XCTUnwrap(api.responsibleProcess(of: getpid()))
        let plain = try spawnPlainSleep()
        defer { terminateChild(plain) }
        let disclaimed = try api.spawnDisclaimed(executable: "/bin/sleep", argv: ["/bin/sleep", "30"], env: [:])
        defer { terminateChild(disclaimed) }

        XCTAssertEqual(api.responsibleProcess(of: plain), baseline)
        XCTAssertEqual(api.responsibleProcess(of: disclaimed), disclaimed)
    }

    private func systemSPI() throws -> Responsibility {
        let api = Responsibility.system
        try XCTSkipUnless(api.isAvailable, "Required responsibility symbols are absent")
        return api
    }

    private func spawnPlainSleep() throws -> Int32 {
        try "/bin/sleep".withCString { executable in
            try "30".withCString { duration in
                var argv: [UnsafeMutablePointer<CChar>?] = [
                    UnsafeMutablePointer(mutating: executable), UnsafeMutablePointer(mutating: duration), nil,
                ]
                var env: [UnsafeMutablePointer<CChar>?] = [nil]
                var pid: Int32 = 0
                let result = argv.withUnsafeMutableBufferPointer { arguments in
                    env.withUnsafeMutableBufferPointer { environment in
                        posix_spawn(&pid, executable, nil, nil, arguments.baseAddress, environment.baseAddress)
                    }
                }
                guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(result)) }
                return pid
            }
        }
    }

    private func terminateChild(_ pid: Int32) {
        guard pid > 0 else { return }
        kill(pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    }
}
