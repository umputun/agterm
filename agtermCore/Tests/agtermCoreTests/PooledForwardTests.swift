import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PooledForwardTests {
    @MainActor
    final class Runner {
        var calls: [[String]] = []
        var pid: Int32? = 100
        var forwardStatus: Int32 = 0
        var holdNextForward = false
        var held: CheckedContinuation<RemoteCommandResult, Never>?

        func run(_ argv: [String]) async -> RemoteCommandResult {
            calls.append(argv)
            switch argv[2] {
            case "forward":
                if holdNextForward {
                    holdNextForward = false
                    return await withCheckedContinuation { held = $0 }
                }
                return RemoteCommandResult(status: forwardStatus, stdout: "", stderr: "")
            case "check":
                guard let pid else { return RemoteCommandResult(status: 255, stdout: "", stderr: "No such file or directory") }
                return RemoteCommandResult(status: 0, stdout: "", stderr: "Master running (pid=\(pid))\r\n")
            default:
                return RemoteCommandResult(status: 0, stdout: "", stderr: "")
            }
        }

        var operations: [String] { calls.map { $0[2] } }

        func release() {
            held?.resume(returning: RemoteCommandResult(status: 0, stdout: "", stderr: ""))
            held = nil
        }
    }

    let runner = Runner()
    let pool = SshConnectionPool(host: "box", root: "/tmp", key: UUID().uuidString) { _ in 0 }
    let spec = "localhost:5001:localhost:3000"

    private func forward(_ events: Box) -> PooledForward {
        PooledForward(pool: pool, user: "forward:t", spec: spec, interval: .milliseconds(10),
                      runner: { [runner] in await runner.run($0) }, onEvent: { events.items.append($0) })
    }

    @MainActor
    final class Box {
        var items: [PortForwardEvent] = []
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func aCloseWhileTheAddIsInFlightCancelsItOnceItLands() async throws {
        let events = Box()
        let forward = forward(events)
        runner.holdNextForward = true

        forward.start()
        #expect(await eventually { runner.held != nil })
        forward.stop()
        #expect(pool.load == [1])
        runner.release()

        #expect(await eventually { runner.operations == ["forward", "cancel"] })
        #expect(await eventually { pool.load == [0] })
        try await Task.sleep(for: .milliseconds(50))
        #expect(runner.operations == ["forward", "cancel"])
        #expect(events.items.isEmpty)
    }

    @Test func aConnectionAnotherUserReplacedGetsTheForwardAddedAgain() async throws {
        let events = Box()
        let forward = forward(events)
        forward.start()
        #expect(await eventually { events.items == [.ready] })

        runner.pid = 200

        #expect(await eventually { runner.operations.filter { $0 == "forward" }.count == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(runner.operations.filter { $0 == "forward" }.count == 2)
        #expect(events.items == [.ready])
        forward.stop()
    }
}
