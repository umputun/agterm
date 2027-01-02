import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct OverlayCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    private final class Wire {
        var replies: [ControlResponse]
        var sent: [ControlRequest] = []
        var slept = 0
        var out: [String] = []
        var err: [String] = []
        var lastLine = ""

        init(_ replies: [ControlResponse]) { self.replies = replies }

        func runner(json: Bool = false) -> HtmlPageRunner {
            HtmlPageRunner(json: json, send: { request in
                self.sent.append(request)
                let response = self.replies.removeFirst()
                let raw = try JSONEncoder().encode(response)
                self.lastLine = String(decoding: raw, as: UTF8.self)
                return SocketReply(response: response, raw: raw)
            }, sleep: { _ in self.slept += 1 }, output: { self.out.append($0) }, errorOutput: { self.err.append($0) })
        }
    }

    private static func outcome(_ state: ControlHtmlPageOutcomeState, _ value: String? = nil) -> ControlResponse {
        ControlResponse(ok: true, result: ControlResult(pageOutcome: ControlHtmlPageOutcome(pageID: "P1", outcome: state, value: value)))
    }

    private static let opened = ControlResponse(ok: true, result: ControlResult(id: "S1", pageID: "P1"))
    private static let open = ControlRequest(cmd: .sessionOverlayOpen, args: ControlArgs(html: "/tmp/r.html"))

    @Test func aBlockedSelectorPrintsTheSubmittedValueAndExitsZero() throws {
        let wire = Wire([Self.opened, Self.outcome(.pending), Self.outcome(.submitted, "a\nb")])
        try wire.runner().block(Self.open)
        #expect(wire.slept == 1)
        #expect(wire.sent.dropFirst().allSatisfy { $0.cmd == .sessionOverlayResult && $0.args?.page == "P1" && $0.target == nil })
        let printed = try JSONDecoder().decode(ControlHtmlPageOutcome.self, from: Data(try #require(wire.out.last).utf8))
        #expect(printed == ControlHtmlPageOutcome(pageID: "P1", outcome: .submitted, value: "a\nb"))
    }

    @Test func aDismissedSelectorExitsTwo() throws {
        let wire = Wire([Self.opened, Self.outcome(.dismissed)])
        #expect(throws: ExitCode(rawValue: 2)) { try wire.runner().block(Self.open) }
        #expect(try #require(wire.out.last).contains(#""outcome":"dismissed""#))
    }

    @Test func aFailedOpenOrPollExitsOne() throws {
        let refused = Wire([ControlResponse(ok: false, error: "overlay already open")])
        #expect(throws: ExitCode.failure) { try refused.runner().block(Self.open) }
        #expect(refused.err.last?.contains("overlay already open") == true)
        let lost = Wire([Self.opened, ControlResponse(ok: false, error: OverlayHtmlError.unknownPage)])
        #expect(throws: ExitCode.failure) { try lost.runner().block(Self.open) }
    }

    @Test func aHudRefusesTheScratchThatAnOverlayTakes() throws {
        #expect(throws: (any Error).self) { try Session.Hud.Open.parse(["hi", "--pane", "scratch"]) }
        #expect(throws: (any Error).self) { try Session.Hud.Update.parse(["hi", "--pane", "scratch"]) }
        _ = try Session.Hud.Open.parse(["hi", "--pane", "right"])
        _ = try Session.Hud.Update.parse(["hi", "--pane", "right"])
        _ = try Session.Overlay.Open.parse(["lazygit", "--pane", "scratch"])
    }

    @Test func pageBodyPrintedToATerminalCarriesNoEscapeSequence() {
        let body = Session.Overlay.Page.terminalSafe("<p>a\u{1B}]52;c;aGk=\u{07}b</p>\n\tc\r\n\u{9B}2J")
        #expect(body == "<p>a\u{FFFD}]52;c;aGk=\u{FFFD}b</p>\n\tc\r\n\u{FFFD}2J")
    }
}
