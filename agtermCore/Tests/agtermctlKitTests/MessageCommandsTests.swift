import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct MessageCommandsTests {
    private let session = "AAAA1111-0000-4000-8000-000000000001"
    private let pane = "BBBB2222-0000-4000-8000-000000000002"
    private let first = UUID(uuidString: "CCCC3333-0000-4000-8000-000000000003")!

    private final class FakeApp {
        var replies: [ControlResponse]
        var requests: [ControlRequest] = []
        var sleeps: [TimeInterval] = []
        var clock: TimeInterval = 0

        init(_ replies: [ControlResponse]) { self.replies = replies }

        var dependencies: MessageReadDependencies {
            MessageReadDependencies(
                send: { request in
                    self.requests.append(request)
                    let response = self.replies.count > 1 ? self.replies.removeFirst() : self.replies[0]
                    return SocketReply(response: response, raw: try JSONEncoder().encode(response))
                },
                sleep: { delay in
                    self.sleeps.append(delay)
                    self.clock += delay
                },
                now: { self.clock })
        }
    }

    private func parse<T: ParsableCommand>(_ argv: [String], as type: T.Type) throws -> T {
        try #require(try Agtermctl.parseAsRoot(["msg"] + argv) as? T)
    }

    private func message(_ id: UUID, body: String, from: String? = nil) -> BusMessage {
        BusMessage(id: id, from: from, to: "\(session):\(pane)", ts: 1, body: body)
    }

    private func reply(_ result: ControlResult?, ok: Bool = true, error: String? = nil) throws -> SocketReply {
        let response = ControlResponse(ok: ok, result: result, error: error)
        return SocketReply(response: response, raw: try JSONEncoder().encode(response))
    }

    private var env: [String: String] { ["AGTERM_SESSION_ID": session, "AGTERM_PANE_ID": pane] }

    @Test func identityComesFromThePanesEnvironment() throws {
        let send = try parse(["send", "hi", "--to", "\(session):right"], as: Msg.Send.self)
        #expect(try send.makeRequest(body: "hi", env: env).args?.identity == "\(session):\(pane)")
    }

    @Test(arguments: [["AGTERM_SESSION_ID": "S"], ["AGTERM_PANE_ID": "P"], ["AGTERM_SESSION_ID": "S", "AGTERM_PANE_ID": ""],
                      ["AGTERM_SESSION_ID": ""], ["AGTERM_PANE_ID": ""], ["AGTERM_SESSION_ID": "", "AGTERM_PANE_ID": ""]])
    func anIncompleteEnvironmentPairIsAnError(_ env: [String: String]) throws {
        let send = try parse(["send", "hi", "--all"], as: Msg.Send.self)
        #expect(throws: SocketClientError.self) { try send.makeRequest(body: "hi", env: env) }
    }

    @Test func sendPrintsTheIdAndReportsRejectionsAsAFailure() throws {
        let clean = try reply(ControlResult(messageID: first.uuidString, delivered: ["a:b"], rejected: []))
        #expect(Msg.Send.output(clean, json: false) == MessageOutput(stdout: first.uuidString + "\n"))

        let partial = try reply(ControlResult(messageID: first.uuidString, delivered: ["a:b"], rejected: [
            MessageRejection(address: "c:d", reason: .mailboxFull), MessageRejection(address: "e:f", reason: .unknownPane)]))
        #expect(Msg.Send.output(partial, json: false) == MessageOutput(
            stdout: first.uuidString + "\n", stderr: "rejected c:d: mailbox full\nrejected e:f: unknown pane\n", failed: true))
        #expect(Msg.Send.output(partial, json: true) == MessageOutput(stdout: partial.line + "\n", failed: true))
    }

    @Test(arguments: [nil, [String](), ["00000000-0000-4000-8000-000000000000"]])
    func readAckFailsWithoutPrintingWhenTheAppDoesNotConfirm(_ acked: [String]?) throws {
        let batch = try reply(ControlResult(messages: [message(first, body: "one")], remaining: 0, acked: acked))
        for argv in [["read", "--ack"], ["read", "--ack", "--json"]] {
            let output = try parse(argv, as: Msg.Read.self).output(batch)
            #expect(output.stdout.isEmpty)
            #expect(output.failed)
            #expect(!output.stderr.isEmpty)
        }
    }

    @Test func waitPollsTheRealReadUntilMailArrives() throws {
        let empty = ControlResponse(ok: true, result: ControlResult(messages: [], remaining: 0, acked: []))
        let mail = ControlResponse(ok: true, result: ControlResult(messages: [message(first, body: "one")], remaining: 0,
                                                                   acked: [first.uuidString]))
        let fake = FakeApp([empty, empty, mail])
        let read = try parse(["read", "--wait", "--ack"], as: Msg.Read.self)

        let outcome = try read.read(read.makeRequest(env: env), dependencies: fake.dependencies)

        guard case .reply(let reply) = outcome else {
            Issue.record("expected a reply")
            return
        }
        #expect(reply.response.result?.messages?.map(\.id) == [first])
        #expect(fake.requests.count == 3)
        #expect(fake.requests.allSatisfy { $0.cmd == .msgRead && $0.args?.ack == true })
        #expect(fake.sleeps == [Msg.Read.pollDelay, Msg.Read.pollDelay])
    }

    @Test func waitTimesOut() throws {
        let fake = FakeApp([ControlResponse(ok: true, result: ControlResult(messages: [], remaining: 0))])
        let read = try parse(["read", "--wait", "--timeout", "1"], as: Msg.Read.self)
        guard case .timedOut = try read.read(read.makeRequest(env: env), dependencies: fake.dependencies) else {
            Issue.record("expected a timeout")
            return
        }
        #expect(fake.clock == 1)
        #expect(Msg.Read.timeoutExitCode == 124)
    }
}
