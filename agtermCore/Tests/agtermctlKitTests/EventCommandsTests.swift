import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct EventCommandsTests {
    private let run = UUID(uuidString: "CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1")!

    @Test func runPollsEmptyPagesWritesNDJSONImmediatelyAndResumesFromCursor() throws {
        let event = ControlEvent(seq: 6, ts: 10, kind: .status,
                                 payload: ControlEventPayload(name: "api", status: "active"))
        var responses = [
            ControlResponse(ok: true, result: ControlResult(events: ControlEventBatch(run: run, next: 5, items: []))),
            ControlResponse(ok: true, result: ControlResult(events: ControlEventBatch(run: run, next: 6, items: [event]))),
        ]
        var requests: [ControlRequest] = []
        var sleeps: [TimeInterval] = []
        var lines: [String] = []
        let dependencies = EventStreamDependencies(
            send: { request in
                requests.append(request)
                return responses.removeFirst()
            },
            sleep: { sleeps.append($0) },
            writeLine: { lines.append($0) }
        )
        let command = try Events.parse(["--json"])
        var state = command.makeState()

        try command.poll(state: &state, dependencies: dependencies)
        try command.poll(state: &state, dependencies: dependencies)

        #expect(requests.count == 2)
        #expect(requests[0] == ControlRequest(cmd: .eventsRead))
        #expect(requests[1].args?.run == run.uuidString)
        #expect(requests[1].args?.after == "5")
        #expect(sleeps == [0.25])
        #expect(lines.count == 1)
        #expect(!lines[0].contains("\n"))
        #expect(try JSONDecoder().decode(ControlEvent.self, from: Data(lines[0].utf8)) == event)
    }

    @Test func aRefusedConnectBacksOffAndResumesFromTheSameCursor() throws {
        var outcomes: [ControlResponse?] = Array(repeating: nil, count: 6) + [
            ControlResponse(ok: true, result: ControlResult(events: ControlEventBatch(run: run, next: 9, items: []))),
            nil,
        ]
        var requests: [ControlRequest] = []
        var sleeps: [TimeInterval] = []
        let dependencies = EventStreamDependencies(
            send: { request in
                requests.append(request)
                guard let response = outcomes.removeFirst() else { throw refused() }
                return response
            },
            sleep: { sleeps.append($0) },
            writeLine: { _ in }
        )
        let command = try Events.parse(["--run", run.uuidString, "--after", "9"])
        var state = command.makeState()

        for _ in 0..<8 { try command.poll(state: &state, dependencies: dependencies) }

        #expect(sleeps == [0.25, 0.5, 1, 2, 4, 4, 0.25, 0.25])
        #expect(requests.allSatisfy { $0.args?.run == run.uuidString && $0.args?.after == "9" })
    }

    @Test func aRefusedConnectGivesUpOnceTheRetryBudgetIsSpent() throws {
        var sleeps: [TimeInterval] = []
        let dependencies = EventStreamDependencies(
            send: { _ in throw refused() }, sleep: { sleeps.append($0) }, writeLine: { _ in }
        )
        let command = try Events.parse(["--run", run.uuidString, "--after", "9"])
        var state = command.makeState()

        let error = try #require(throws: SocketClientError.self) {
            for _ in 0..<100 { try command.poll(state: &state, dependencies: dependencies) }
        }

        #expect(error.connectErrno == ECONNREFUSED)
        let waited = sleeps.reduce(0, +)
        #expect(waited >= EventStreamState.retryBudget)
        #expect(waited < EventStreamState.retryBudget + EventStreamState.maxRetryDelay)
    }
}

private func refused() -> SocketClientError {
    SocketClientError("connect failed: Connection refused", connectErrno: ECONNREFUSED)
}
