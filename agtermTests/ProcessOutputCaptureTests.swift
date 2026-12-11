import XCTest
@testable import agterm

final class ProcessOutputCaptureTests: XCTestCase {
    func testCaptureCollectsBothStreamsPastThePipeBuffer() throws {
        let process = shell("head -c 200000 /dev/zero | tr '\\0' x; head -c 200000 /dev/zero | tr '\\0' y >&2")
        let capture = try ProcessOutputCapture(attachingTo: process)
        try process.run()
        capture.didLaunch()

        let output = try XCTUnwrap(capture.collect(until: .now() + 5))

        XCTAssertEqual(output.stdout.count, 200_000)
        XCTAssertEqual(output.stderr.count, 200_000)
        XCTAssertEqual(output.stdout.first, "x")
        XCTAssertEqual(output.stderr.first, "y")
    }

    func testCollectMissReleasesBothReadEndsWhileAWriterStaysOpen() throws {
        let process = shell("echo row; echo notice >&2")
        let capture = try ProcessOutputCapture(attachingTo: process)
        let held = try heldWriteEnds(of: process)
        defer { held.forEach { close($0) } }
        try process.run()
        capture.didLaunch()
        process.waitUntilExit()

        XCTAssertNil(capture.collect(until: .now() + 0.25))

        for fd in held {
            XCTAssertTrue(waitForBrokenPipe(fd, within: 2), "a missed collect must close the read end behind fd \(fd)")
        }
    }

    private func heldWriteEnds(of process: Process) throws -> [Int32] {
        try [process.standardOutput, process.standardError].map { handle in
            let source = try XCTUnwrap(handle as? FileHandle).fileDescriptor
            let fd = dup(source)
            XCTAssertGreaterThanOrEqual(fd, 0)
            XCTAssertEqual(fcntl(fd, F_SETNOSIGPIPE, 1), 0)
            return fd
        }
    }

    private func shell(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        return process
    }

    private func waitForBrokenPipe(_ fd: Int32, within seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if write(fd, "x", 1) == -1, errno == EPIPE { return true }
            usleep(10_000)
        }
        return false
    }
}
