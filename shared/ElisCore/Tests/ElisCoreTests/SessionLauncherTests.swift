import ElisCore
import Foundation
import Testing

struct SessionLauncherTests {
    @Test func availableListsTerminalAndAgentsFoundOnPath() {
        let installed: Set = ["/opt/homebrew/bin/codex", "/Users/me/.local/bin/claude", "/usr/bin/agy"]
        let found = SessionLauncher.available(path: "/usr/bin::/Users/me/.local/bin:/opt/homebrew/bin") {
            installed.contains($0)
        }
        #expect(found == [.terminal, .claude, .codex, .antigravity])
    }

    @Test(arguments: [
        (["claude"], SessionLauncher.claude),
        (["/Users/me/.local/bin/claude", "--resume"], .claude),
        (["node", "--no-warnings", "/opt/homebrew/bin/codex"], .codex),
        (["agy"], .antigravity),
        (["opencode", "run"], .opencode),
        (["vim", "claude"], nil),
        (["node", "server.js"], nil),
        ([], nil)
    ])
    func agentMatchesForegroundArgv(argv: [String], expected: SessionLauncher?) {
        #expect(SessionLauncher.agent(argv: argv) == expected)
    }

    @Test(arguments: [
        ([["/bin/zsh", "-l", "/tmp/PR-1.command"], ["claude", "review"]], SessionLauncher.claude),
        ([["-claude"]], .claude),
        ([["make"], ["cc", "a.c"]], nil),
        ([], nil)
    ])
    func agentFoundAnywhereInForegroundGroup(group: [[String]], expected: SessionLauncher?) {
        #expect(SessionLauncher.agent(group: group) == expected)
    }

    @Test func availableKeepsTerminalWithNothingInstalled() {
        #expect(SessionLauncher.available(path: "") { _ in true } == [.terminal])
    }

    @Test(arguments: [
        (#"{"pid":1,"sessionId":"ab-12_C","cwd":"/Users/me/it's here"}"#, #"cd '/Users/me/it'\''s here' && claude --resume ab-12_C"#),
        (#"{"sessionId":"ab12"}"#, "claude --resume ab12"),
        (#"{"sessionId":"ab12","cwd":""}"#, "claude --resume ab12"),
        (#"{"sessionId":"ab;rm -rf ~","cwd":"/tmp"}"#, nil),
        (#"{"sessionId":"","cwd":"/tmp"}"#, nil),
        (#"{"sessionId":"абв","cwd":"/tmp"}"#, nil),
        (#"{"sessionId":"ab12","cwd":"/tmp/x\u0003\nrm -rf ~"}"#, nil),
        (#"{"sessionId":"ab12","cwd":"/tmp/a\\';touch x #"}"#, nil),
        (#"{"cwd":"/tmp"}"#, nil),
        ("not json", nil)
    ] as [(String, String?)])
    func claudeResumeLineQuotesTheFolderAndRefusesAnUnsafeID(json: String, expected: String?) {
        #expect(SessionLauncher.claudeResumeLine(json: Data(json.utf8)) == expected)
    }

    @Test(arguments: [
        (#"{"sessionId":"abc-1_2","cwd":"/x"}"#, "abc-1_2"),
        (#"{"sessionId":"a b"}"#, nil),
        ("{}", nil)
    ] as [(String, String?)])
    func claudeSessionIDReadsAPlainToken(json: String, expected: String?) {
        #expect(SessionLauncher.claudeSessionID(json: Data(json.utf8)) == expected)
    }

    @MainActor @Test func dropTextJoinsIdsWithCommas() {
        let agent = Session(initialCwd: "/a")
        agent.agentSessionID = "c1"
        let remote = Session(initialCwd: "/b", remoteHost: "far", remoteSessionID: "R")
        let plain = Session(initialCwd: "/c")
        #expect(Session.dropText([agent, remote, plain]) == "\(agent.id.uuidString),R,\(plain.id.uuidString)")
        #expect(Session.dropText([]) == nil)
    }

    @Test func dropTextExcludesOwnID() {
        #expect(Session.dropText("a,b,c", excluding: "a") == "b,c")
        #expect(Session.dropText("a", excluding: "a") == nil)
        #expect(Session.dropText("a,b", excluding: nil) == "a,b")
    }

    @MainActor @Test(arguments: ["R\u{1b}[2J", "R\nrm -rf ~"])
    func aRemoteIdThatIsNotAPlainTokenDropsAsTheLocalId(remoteID: String) {
        let remote = Session(initialCwd: "/b", remoteHost: "far", remoteSessionID: remoteID)
        #expect(remote.dropID == remote.id.uuidString)
    }
}

struct TitleSpinnerTests {
    @Test(arguments: [
        ("✳ Elis workspace", "Elis workspace"),
        ("◑ Elis workspace", "Elis workspace"),
        ("⠂ Fix tests", "Fix tests"),
        ("· ✶ Thinking", "Thinking"),
        ("[ ! ] Action Required | w", "Action Required | w"),
        ("[ . ] Action Required | w", "Action Required | w"),
        ("vim notes.md", "vim notes.md"),
        ("✳", "✳")
    ])
    func stripsLeadingSpinnerGlyphs(title: String, expected: String) {
        #expect(Session.strippingTitleSpinner(title) == expected)
    }
}
