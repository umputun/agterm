import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct SessionCloseCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    @Test func ordinaryCloseStillAcceptsRelativeWindowSelectors() throws {
        for window in ["active", "4ad2"] {
            #expect(try request(["session", "close", "--target", "x", "--window", window])
                == ControlRequest(cmd: .sessionClose, target: "x", args: ControlArgs(window: window)))
        }
    }

    @Test func checkedCloseUsesItsOwnCommandAndPreservesAnEmptyExpectation() throws {
        let id = UUID().uuidString
        let child = UUID().uuidString
        let page = UUID().uuidString
        let window = UUID().uuidString
        let command = ["session", "close", "--target", id, "--window", window, "--expect-companions"]

        #expect(try request(command + [""]) == ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(window: window, expectCompanions: [])))
        #expect(try request(command + ["\(child.lowercased()), \(page)"])
            == ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(window: window, expectCompanions: [child, page])))
    }

    @Test func checkedCloseRejectsInvalidListsAndIncompatibleOptions() throws {
        let id = UUID().uuidString
        let window = UUID().uuidString
        let command = ["session", "close", "--expect-companions", ""]
        let targeted = command + ["--target", id, "--window", window]
        #expect(throws: ValidationError.self) { try request(command + ["--target", id]) }
        #expect(throws: ValidationError.self) { try request(command) }
        #expect(throws: ValidationError.self) { try request(command + ["--target", String(id.prefix(8)), "--window", window]) }
        #expect(throws: ValidationError.self) { try request(targeted + ["--target", id]) }
        #expect(throws: ValidationError.self) { try request(targeted + ["--undoable"]) }
        #expect(throws: ValidationError.self) { try request(targeted + ["--terminate"]) }
        #expect(throws: ValidationError.self) { try request(command + ["--target", id, "--window", "active"]) }
        #expect(throws: ValidationError.self) { try request(targeted + ["--op-id", "op", "--epoch", "epoch"]) }
        for list in ["active", String(id.prefix(8)), "\(id),", ",\(id)", "\(id),,\(id)"] {
            #expect(throws: ValidationError.self) { try request(["session", "close", "--target", id, "--window", window, "--expect-companions", list]) }
        }
    }

    private static let forwards: [(AttachedForward, ControlRequest)] = [
        (.terminate(sessions: ["a"], undoable: false), ControlRequest(cmd: .sessionClose, target: "a")),
        (.terminate(sessions: ["a", "b"], undoable: true),
         ControlRequest(cmd: .sessionClose, target: "a", args: ControlArgs(targets: ["a", "b"], undoable: true))),
        (.duplicate(after: "s", cwd: "-d"), ControlRequest(cmd: .sessionNew, args: ControlArgs(cwd: "-d", noSelect: true, after: "s"))),
        (.duplicate(after: "s", cwd: nil), ControlRequest(cmd: .sessionNew, args: ControlArgs(noSelect: true, after: "s"))),
        (.split(session: "s", mode: "on", axis: "horizontal"),
         ControlRequest(cmd: .sessionSplit, target: "s", args: ControlArgs(mode: "on", axis: "horizontal"))),
        (.split(session: "s", mode: "off", axis: nil), ControlRequest(cmd: .sessionSplit, target: "s", args: ControlArgs(mode: "off"))),
        (.closeSplit(session: "s", paneID: "p"),
         ControlRequest(cmd: .sessionSplitClosePane, target: "s", args: ControlArgs(paneID: "p"))),
        (.scratch(session: "s", mode: "on", command: "-x"),
         ControlRequest(cmd: .sessionScratch, target: "s", args: ControlArgs(mode: "on", command: "-x"))),
        (.scratch(session: "s", mode: "toggle", command: nil), ControlRequest(cmd: .sessionScratch, target: "s", args: ControlArgs(mode: "toggle"))),
    ]

    @Test(arguments: forwards.map(\.0))
    func anAttachedForwardParsesOnItsOriginAsItsCommand(forward: AttachedForward) throws {
        let expected = try #require(Self.forwards.first { $0.0 == forward }?.1)

        let parsed = try request(forward.originArgv)

        #expect(parsed == expected)
        #expect(parsed.cmd == forward.command)
    }

    @Test(arguments: ["on", "off", "toggle"])
    func anAttachedSplitAsksItsOriginToKeepTheFocus(mode: String) throws {
        let forward = AttachedForward.split(session: "s", mode: mode, axis: nil)

        #expect(forward.attachesPane)
        #expect(try request(forward.originArgv + ["--attach-pending"]).args?.attachPending == true)
    }
}

extension AttachedForward {
    var originArgv: [String] { words + ["--json"] + (operands.isEmpty ? [] : ["--"] + operands) }
}
