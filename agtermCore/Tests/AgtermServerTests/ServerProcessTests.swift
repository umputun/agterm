import Foundation
import Testing
@testable import AgtermServerKit

struct ServerProcessTests {
    #if os(Linux)
    private static var server: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/debug/agterm-server").path
    }

    @Test func cleanExecClosesInheritedDescriptors() throws {
        let script = "exec 7</dev/null 9</dev/null; exec \"$0\" \(CleanExec.argument) /bin/ls /proc/self/fd"
        let output = try ServerProcess.run(["/bin/sh", "-c", script, Self.server], environment: [:], timeout: 10)

        #expect(output.status == 0)
        #expect(output.stdout.split(separator: "\n").sorted() == ["0", "1", "2", "3"])
    }

    #endif

    @Test func outputASurvivorStillHoldsIsReportedIncomplete() throws {
        let hold = FileManager.default.temporaryDirectory.appendingPathComponent("agts-hold-\(UUID().uuidString)").path
        FileManager.default.createFile(atPath: hold, contents: Data())
        defer { try? FileManager.default.removeItem(atPath: hold) }
        let survivor = "echo early; (while [ -e '\(hold)' ]; do sleep 0.05; done; echo late) &"

        let output = try ServerProcess.run(["/bin/sh", "-c", survivor], environment: [:], timeout: 5)

        #expect(output.status == 0)
        #expect(!output.stdoutComplete)
    }

    @Test func inputTheChildNeverReadsIsBoundedByTheTimeout() {
        let finished = Self.within(5) {
            _ = try? ServerProcess.run(["/bin/sleep", "30"], environment: [:], input: Data(count: 1 << 20), timeout: 0.3)
            return true
        }

        #expect(finished == true)
    }

    @Test func outputWrittenBeforeTheChildReadsItsInputIsDrained() throws {
        let output = Self.within(5) {
            try? ServerProcess.run(["/bin/sh", "-c", "head -c 200000 /dev/zero; cat >/dev/null; echo done >&2"],
                                   environment: [:], input: Data(count: 200_000), timeout: 4)
        } ?? nil

        #expect(output?.stdout.utf8.count == 200_000)
        #expect(output?.stderr == "done\n")
    }

    // regression: on Linux a daemon inherited every descriptor not marked close-on-exec and held it for life
    @Test func aChildGetsNoDescriptorBeyondItsStandardThree() throws {
        var fds: [Int32] = [-1, -1]
        #expect(pipe(&fds) == 0)
        defer { fds.forEach { close($0) } }

        let output = try ServerProcess.run(["/bin/sh", "-c", "test -e /dev/fd/\(fds[1]) && echo open || echo closed"],
                                           environment: [:], timeout: 5)

        #expect(output.stdout == "closed\n")
    }

    private final class Box<T>: @unchecked Sendable {
        var value: T?
    }

    private static func within<T>(_ seconds: TimeInterval, _ body: @escaping @Sendable () -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Thread {
            box.value = body()
            done.signal()
        }.start()
        return done.wait(timeout: .now() + seconds) == .success ? box.value : nil
    }
}
