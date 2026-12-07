import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct AgentTranscriptTests {
    private final class Chain {
        var lines: [String] = []
        private var last: String?

        func prompt(_ text: String, id: String = "p1") {
            add(["type": "user", "promptId": id, "message": ["role": "user", "content": text]])
        }

        func toolResult(prompt id: String = "p1") {
            add(["type": "user", "promptId": id, "message": ["role": "user", "content": [["type": "tool_result", "content": "ok"]]]])
        }

        func meta(_ text: String) {
            add(["type": "user", "isMeta": true, "message": ["role": "user", "content": [["type": "text", "text": text]]]])
        }

        func say(_ text: String, marked key: String? = nil) {
            var entry: [String: Any] = ["type": "assistant", "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]
            if let key { entry[key] = true }
            add(entry)
        }

        func think(_ text: String, signature: String) {
            add(["type": "assistant", "message": ["role": "assistant", "content": [["type": "thinking", "thinking": text, "signature": signature]]]])
        }

        func call(_ id: String = "call") {
            add(["type": "assistant", "message": ["role": "assistant",
                                                   "content": [["type": "tool_use", "id": id, "name": "AskUserQuestion", "input": [:]]]]])
        }

        func unlinked(_ text: String) {
            lines.append(Self.json(["type": "assistant", "uuid": UUID().uuidString,
                                    "message": ["role": "assistant", "content": [["type": "text", "text": text]]]]))
        }

        private func add(_ entry: [String: Any]) {
            var entry = entry
            let uuid = UUID().uuidString
            entry["uuid"] = uuid
            entry["parentUuid"] = last ?? NSNull()
            last = uuid
            lines.append(Self.json(entry))
        }

        static func json(_ object: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }

        static func field(_ number: UInt8, _ bytes: [UInt8]) -> [UInt8] {
            [number << 3 | 2, UInt8(bytes.count)] + bytes
        }

        static func signature(header: [UInt8], version: UInt8 = 4, key: [UInt8] = [0x12]) -> String {
            let body = field(1, header) + field(2, Array(repeating: 7, count: 12))
            return Data([0x08, version] + key + [UInt8(body.count)] + body).base64EncodedString()
        }

        static func header(_ kind: String) -> [UInt8] {
            [0x08, 0x14, 0x18, 0x02, 0x38, 0x01] + field(8, Array(kind.utf8))
        }

        func excerpt(call: String = "call", prompt: String = "p1") -> AgentTranscript.Excerpt {
            AgentTranscript.excerpt(lines: lines.map { Data($0.utf8)[...] },
                                    anchor: AgentTranscript.Anchor(path: "", toolUseID: call, promptID: prompt))
        }
    }

    @Test func theTurnsTextFromItsPromptToTheCallIsKeptOldestFirst() {
        let chain = Chain()
        chain.prompt("earlier", id: "p0")
        chain.say("old turn")
        chain.prompt("deploy it")
        chain.say("Checking the build.")
        chain.toolResult()
        chain.say("Two ways to ship it:")
        chain.call()

        #expect(chain.excerpt() == .text("Checking the build.\n\nTwo ways to ship it:"))
    }

    @Test func aCallNotWrittenYetIsPending() {
        let chain = Chain()
        chain.prompt("go")
        chain.say("Thinking about it.")

        #expect(chain.excerpt() == .pending)
    }

    @Test func entriesOffTheCallsChainAndInjectedTextAreLeftOut() {
        let chain = Chain()
        chain.prompt("go")
        chain.say("Shown.")
        chain.unlinked("another branch")
        chain.meta("reminder")
        chain.say("injected", marked: "isMeta")
        chain.say("subagent", marked: "isSidechain")
        chain.call()

        #expect(chain.excerpt() == .text("Shown."))
    }

    @Test func aPromptQueuedMidTurnDoesNotEndIt() {
        let chain = Chain()
        chain.prompt("go")
        chain.say("First part.")
        chain.prompt("also check the tests", id: "p2")
        chain.say("Second part.")
        chain.call()

        #expect(chain.excerpt() == .text("First part.\n\nSecond part."))
    }

    @Test func aChainThatNeverReachesTheNamedPromptHasNoExcerpt() {
        let chain = Chain()
        chain.prompt("earlier", id: "p0")
        chain.say("old turn")
        chain.call()

        #expect(chain.excerpt() == .text(nil))
    }

    @Test func aParentChainThatLoopsBackHasNoExcerpt() {
        let chain = Chain()
        chain.lines = [
            Chain.json(["type": "assistant", "uuid": "a", "parentUuid": "b",
                        "message": ["role": "assistant", "content": [["type": "tool_use", "id": "call", "name": "AskUserQuestion", "input": [:]]]]]),
            Chain.json(["type": "assistant", "uuid": "b", "parentUuid": "a",
                        "message": ["role": "assistant", "content": [["type": "text", "text": "loop"]]]]),
        ]

        #expect(chain.excerpt() == .text(nil))
    }

    @Test func aThinkingBlockIsShownOnlyWhenItsSignatureHeaderNamesItNarration() {
        let chain = Chain()
        chain.prompt("go")
        chain.think("private reasoning", signature: Chain.signature(header: Chain.header("thinking")))
        chain.think("Two ways to ship it.", signature: Chain.signature(header: Chain.header("narration")))
        chain.think("misplaced tag", signature: Chain.signature(header: Chain.header("thinking") + Chain.field(9, Array("narration".utf8))))
        chain.think("unsigned", signature: "not base64")
        chain.think("cut short", signature: Data([0x08, 0x04, 0x12, 0x40, 0x0a]).base64EncodedString())
        chain.think("retagged", signature: Chain.signature(header: Chain.header("narration") + Chain.field(8, Array("thinking".utf8))))
        chain.think("fixed tag first", signature: Chain.signature(header: [0x45, 1, 2, 3, 4] + Chain.header("narration")))
        chain.think("other envelope", signature: Chain.signature(header: Chain.header("narration"), version: 5))
        chain.think("overlong key", signature: Chain.signature(header: Chain.header("narration"), key: [0x92] + Array(repeating: 0x80, count: 8) + [0x02]))
        chain.call()

        #expect(chain.excerpt() == .text("Two ways to ship it."))
    }

    @Test func aTurnWithNoTextHasNoExcerpt() {
        let chain = Chain()
        chain.prompt("go")
        chain.call()

        #expect(chain.excerpt() == .text(nil))
    }

    @Test func controlCharactersTheHostRefusesBecomeSpaces() {
        #expect(AgentTranscript.shown("a\u{1b}[31mb\tc\r\nd\u{85}e") == "a [31mb\tc \nd e")
        #expect(AgentTranscript.shown("a\u{1b}b").map { $0.unicodeScalars.allSatisfy(PendingAsk.isContextScalar) } == true)
    }

    @Test func aLongTurnKeepsItsEndFromAWordAfterAnEllipsisWithinTheByteCap() throws {
        let words = (1...1500).map { "слово\($0)" }.joined(separator: " ")
        let shown = try #require(AgentTranscript.shown(words))

        #expect(shown.utf8.count <= PendingAsk.maxContextBytes)
        #expect(shown.hasPrefix("…слово"))
        #expect(shown.hasSuffix("слово1500"))
    }

    @Test func theFileIsReadAgainUntilTheCallIsWrittenAndGivenUpAfterTheWait() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("t.jsonl")
        let chain = Chain()
        chain.prompt("go")
        chain.say("Pick one.")
        try Data((chain.lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        let anchor = AgentTranscript.Anchor(path: file.path, toolUseID: "call", promptID: "p1")
        var sleeps = 0

        let found = AgentTranscript.excerpt(anchor) { _ in
            sleeps += 1
            chain.call()
            try? Data((chain.lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        }
        #expect(found == "Pick one.")
        #expect(sleeps == 1)

        sleeps = 0
        let missing = AgentTranscript.Anchor(path: file.path, toolUseID: "other", promptID: "p1")
        #expect(AgentTranscript.excerpt(missing) { _ in sleeps += 1 } == nil)
        #expect(sleeps == Int((AgentTranscript.wait / AgentTranscript.step).rounded()))
    }

    @Test func aLongFileIsReadFromItsTailWithThePartialFirstLineDropped() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("t.jsonl")
        let chain = Chain()
        chain.say(String(repeating: "x", count: AgentTranscript.tailBytes))
        chain.prompt("go")
        chain.say("Pick one.")
        chain.call()
        try Data((chain.lines.joined(separator: "\n") + "\n").utf8).write(to: file)

        #expect(AgentTranscript.tail(file.path).count == 3)
        #expect(AgentTranscript.excerpt(AgentTranscript.Anchor(path: file.path, toolUseID: "call", promptID: "p1")) { _ in } == "Pick one.")
        #expect(AgentTranscript.tail(dir.appendingPathComponent("missing").path).isEmpty)
    }
}
