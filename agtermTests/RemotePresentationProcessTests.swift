import XCTest
@testable import agterm
import agtermCore

@MainActor
final class RemotePresentationProcessTests: XCTestCase {
    private var lines: [String] = []
    private var closes: [String] = []

    private func open(_ argv: [String]) -> RemotePresentationLink {
        RemotePresentationProcess().open(
            argv,
            onLine: { [weak self] in self?.lines.append(String(decoding: $0, as: UTF8.self)) },
            onClose: { [weak self] in self?.closes.append($0) })
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) {
        let met = expectation(description: "condition met")
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
            met.fulfill()
        }
        wait(for: [met], timeout: timeout + 1)
    }

    // the exit was reported while the child's last lines were still queued for delivery
    func testTheCloseArrivesAfterEveryLineTheChildWrote() {
        var order: [String] = []
        let link = RemotePresentationProcess().open(
            ["/bin/sh", "-c", "i=0; while [ $i -lt 200 ]; do echo line$i; i=$((i+1)); done"],
            onLine: { _ in order.append("line") },
            onClose: { _ in order.append("close") })
        Thread.sleep(forTimeInterval: 0.5)

        waitUntil { order.contains("close") }

        XCTAssertEqual(order.count, 201)
        XCTAssertEqual(order.last, "close")
        _ = link
    }

    // the stderr reader was stopped by stdout's end before it read the last lines that name the cause
    func testALoginTheAgentRefusedClosesWithTheRefusalReason() {
        let link = open(["/bin/sh", "-c", "echo 'sign_and_send_pubkey: signing failed from agent: agent refused operation' >&2; "
                         + "for i in 1 2 3 4 5 6 7 8 9 10; do echo \"debug3: fallback key $i\" >&2; done; "
                         + "printf 'me@host: Permission denied (publickey).' >&2; exit 255"])

        waitUntil { !self.closes.isEmpty }

        XCTAssertEqual(closes, [RemotePresentationConnection.agentRefusedReason])
        _ = link
    }

    // a frame over the pipe's 64 KiB, a maximal ask answer, was cut short and ended the link
    func testAFrameLargerThanThePipeArrivesWholeAndInOrder() {
        let big = String(repeating: "x", count: 128 * 1024)
        let link = open(["/bin/cat"])

        link.send(Data((big + "\n").utf8))
        link.send(Data("marker\n".utf8))
        waitUntil { self.lines.count == 2 || !self.closes.isEmpty }

        XCTAssertEqual(lines.map(\.count), [big.count, 6])
        XCTAssertEqual(lines.last, "marker")
        XCTAssertEqual(closes, [])
        link.stop()
    }
}
