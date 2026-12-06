import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct QuestionPresenceTests {
    final class Runs {
        var commands: [[String]] = []
    }

    final class Gates {
        var waiting: [String: CheckedContinuation<Void, Never>] = [:]
        var cleared = false

        func release(_ viewer: String) { waiting.removeValue(forKey: viewer)?.resume() }
    }

    let paneA = UUID()
    let paneB = UUID()

    private func presence(_ runs: Runs, stdout: String = "") -> QuestionPresence {
        var tokens = ["v1", "v2", "v3"].makeIterator()
        return QuestionPresence(host: "mac", run: { argv, _ in
            runs.commands.append(argv)
            return (0, stdout)
        }, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) }, token: { tokens.next() ?? "v?" })
    }

    private func command(_ pane: UUID, _ viewer: String, close: Bool = false) -> [String] {
        let arguments = ["question", "presence", "--pane-id", pane.uuidString, "--viewer", viewer] + (close ? ["--close"] : [])
        return (try? RemoteSession.controlCommand(host: "mac", arguments: arguments)) ?? []
    }

    @Test func showingAPaneMarksItOpenOnceUnderAFreshViewer() async {
        let runs = Runs()
        let presence = presence(runs)
        presence.show(paneA)
        presence.show(paneA)

        #expect(await eventually { runs.commands.count == 1 })
        #expect(presence.shown?.pane == paneA)
        #expect(presence.shown?.viewer == "v1")
        #expect(runs.commands == [command(paneA, "v1")])
    }

    @Test func switchingPanesClearsTheOldViewerAndLeavingClearsTheLast() async {
        let runs = Runs()
        let presence = presence(runs)
        presence.show(paneA)
        #expect(await eventually { runs.commands.count == 1 })
        presence.show(paneB)
        #expect(await eventually { runs.commands.count == 3 })
        presence.stop()
        #expect(await eventually { runs.commands.count == 4 })

        #expect(runs.commands.first == command(paneA, "v1"))
        #expect(Set(runs.commands.dropFirst().prefix(2)) == [command(paneA, "v1", close: true), command(paneB, "v2")])
        #expect(runs.commands.last == command(paneB, "v2", close: true))
        #expect(presence.shown == nil)
    }

    @Test func theShownPaneIsReportedKeptOnlyAfterAnAcknowledgedReply() async {
        let runs = Runs()
        var reports: [Bool] = []
        let viewer = presence(runs, stdout: #"{"ok":true}"#)
        viewer.show(paneA) { reports.append($0) }

        #expect(await eventually { reports == [true] })
    }

    @Test(arguments: [
        (Int32(0), #"{"ok":true}"#, true),
        (Int32(1), #"{"ok":false,"error":"question.presence is not served by this agterm"}"#, true),
        (Int32(1), #"{"ok":false,"error":"invalid request: Cannot initialize Command from invalid String value question.presence"}"#, true),
        (Int32(1), #"{"ok":false,"error":"viewer closed"}"#, false),
        (Int32(64), "Error: Unexpected argument 'presence'", false),
        (Int32(1), "", false),
        (Int32(-1), "", false),
    ])
    func aReplyKeepsThePaneOnlyWhenTheHostSaysSo(status: Int32, stdout: String, kept: Bool) {
        #expect(QuestionPresence.kept(status: status, stdout: stdout) == kept)
    }

    @Test func clearedWaitsForTheAnswerToEveryClearSent() async {
        let gates = Gates()
        var tokens = ["v1", "v2"].makeIterator()
        let presence = QuestionPresence(host: "mac", run: { argv, _ in
            let line = argv.joined(separator: " ")
            guard line.contains("--close") else { return (0, "") }
            await withCheckedContinuation { gates.waiting[line.contains("v1") ? "v1" : "v2"] = $0 }
            return (0, "")
        }, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) }, token: { tokens.next() ?? "v?" })
        presence.show(paneA)
        presence.show(paneB)
        presence.stop()
        Task { await presence.cleared(); gates.cleared = true }
        #expect(await eventually { gates.waiting.count == 2 })

        gates.release("v2")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!gates.cleared)
        gates.release("v1")
        #expect(await eventually { gates.cleared })
    }

    @Test func stoppingWithNothingShownSendsNothing() async {
        let runs = Runs()
        presence(runs).stop()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(runs.commands.isEmpty)
    }
}
