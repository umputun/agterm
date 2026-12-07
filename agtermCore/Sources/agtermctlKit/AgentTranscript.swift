import Foundation
import agtermCore

/// AgentTranscript takes an excerpt of the text Claude Code wrote in the turn that asks a question, from its JSONL
/// transcript, so the phone list can show it beside the question.
enum AgentTranscript {
    /// Anchor names the question's own tool call and the prompt that started its turn, both from the hook payload.
    struct Anchor: Equatable {
        let path: String
        let toolUseID: String
        let promptID: String
    }

    /// Excerpt is a reading of the transcript: the call not written yet, or the turn's text, nil when it has none.
    enum Excerpt: Equatable {
        case pending
        case text(String?)
    }

    /// tailBytes bounds each read; the current turn sits at the end of the file.
    static let tailBytes = 512 * 1024
    /// wait bounds how long the call may take to reach the transcript: Claude Code writes the message holding it just
    /// after the PreToolUse hook starts.
    static let wait: TimeInterval = 2
    static let step: TimeInterval = 0.1

    /// excerpt reads `anchor` until its call is written, up to `wait`; nil when it never is or the turn has no text.
    static func excerpt(_ anchor: Anchor, sleep: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) -> String? {
        var waited: TimeInterval = 0
        while true {
            if case .text(let text) = excerpt(lines: tail(anchor.path), anchor: anchor) { return text }
            guard waited < wait else { return nil }
            sleep(step)
            waited += step
        }
    }

    /// tail is the file's last `tailBytes`, split into lines, a line cut by the start dropped.
    static func tail(_ path: String) -> [Data.SubSequence] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return [] }
        var lines = data.split(separator: UInt8(ascii: "\n"))
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    /// excerpt walks the parent links from the entry holding the call back to the prompt `anchor` names, collecting the
    /// assistant's own text; a chain that ends before that prompt has no excerpt, as it cannot tell where the turn began.
    static func excerpt(lines: [Data.SubSequence], anchor: Anchor) -> Excerpt {
        var entries: [String: [String: Any]] = [:]
        var call: [String: Any]?
        for line in lines {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let uuid = entry["uuid"] as? String else { continue }
            entries[uuid] = entry
            if blocks(entry).contains(where: { $0["type"] as? String == "tool_use" && $0["id"] as? String == anchor.toolUseID }) {
                call = entry
            }
        }
        var texts: [String] = []
        var bytes = 0
        var visited: Set<String> = []
        var current = call
        guard current != nil else { return .pending }
        while let entry = current {
            // a parent chain that loops back is malformed, so it gives no excerpt rather than walking forever
            guard let uuid = entry["uuid"] as? String, visited.insert(uuid).inserted else { return .text(nil) }
            if entry["type"] as? String == "user", entry["isMeta"] as? Bool != true, isPrompt(entry),
               entry["promptId"] as? String == anchor.promptID {
                return .text(shown(texts.reversed().joined(separator: "\n\n")))
            }
            let marked = entry["isMeta"] as? Bool == true || entry["isSidechain"] as? Bool == true
            if entry["type"] as? String == "assistant", !marked, bytes < PendingAsk.maxContextBytes {
                for block in blocks(entry).reversed() {
                    guard let text = shownText(block)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                    texts.append(text)
                    bytes += text.utf8.count
                }
            }
            current = (entry["parentUuid"] as? String).flatMap { entries[$0] }
        }
        return .text(nil)
    }

    private static func blocks(_ entry: [String: Any]) -> [[String: Any]] {
        (entry["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    /// shownText is a block's text as Claude Code shows it: a text block, or a thinking block holding the prose it
    /// renders as a summary. The reasoning beside that prose is also a thinking block and is never shown.
    private static func shownText(_ block: [String: Any]) -> String? {
        switch block["type"] as? String {
        case "text": return block["text"] as? String
        case "thinking": return isNarration(block) ? block["thinking"] as? String : nil
        default: return nil
        }
    }

    private enum Field: Equatable {
        case number(UInt64)
        case bytes(Data)
    }

    /// isNarration is whether a thinking block's signature names it narration in its header: field 8 of the record in
    /// field 1 of field 2, under an envelope whose field 1 is 4. Each step must appear exactly once, and an unknown or
    /// malformed signature is not narration, so a format change loses the excerpt rather than showing reasoning.
    private static func isNarration(_ block: [String: Any]) -> Bool {
        guard let signature = block["signature"] as? String, let data = Data(base64Encoded: signature),
              let envelope = fields(data), envelope[1] == [.number(4)],
              case .bytes(let body)? = single(envelope[2]), let record = fields(body),
              case .bytes(let header)? = single(record[1]), let tags = fields(header),
              case .bytes(let kind)? = single(tags[8]) else { return false }
        return kind.elementsEqual("narration".utf8)
    }

    private static func single(_ values: [Field]?) -> Field? {
        values?.count == 1 ? values?.first : nil
    }

    /// fields reads a protobuf record's fields by number, every value of a repeated one kept and a fixed-width value as
    /// its raw bytes; nil for a record cut short, an overlong varint or an unknown wire type.
    private static func fields(_ data: Data) -> [UInt64: [Field]]? {
        var index = data.startIndex
        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < data.endIndex, shift < 64 {
                let byte = data[index]
                index += 1
                guard shift < 63 || byte <= 1 else { return nil }
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        var found: [UInt64: [Field]] = [:]
        while index < data.endIndex {
            guard let key = varint() else { return nil }
            switch key & 7 {
            case 0:
                guard let value = varint() else { return nil }
                found[key >> 3, default: []].append(.number(value))
            case 1, 2, 5:
                let length = key & 7 == 2 ? varint() : (key & 7 == 1 ? 8 : 4)
                guard let length, length <= UInt64(data.endIndex - index) else { return nil }
                let end = index + Int(length)
                found[key >> 3, default: []].append(.bytes(data[index..<end]))
                index = end
            default:
                return nil
            }
        }
        return found
    }

    /// isPrompt is a user entry carrying typed text, not a tool's result.
    private static func isPrompt(_ entry: [String: Any]) -> Bool {
        let content = (entry["message"] as? [String: Any])?["content"]
        return content is String || blocks(entry).contains { $0["type"] as? String == "text" }
    }

    /// shown turns control characters `PendingAsk` refuses into spaces and keeps the end of a text over the cap, from
    /// its first word, after an ellipsis.
    static func shown(_ text: String) -> String? {
        let scalars = text.unicodeScalars.map { PendingAsk.isContextScalar($0) ? $0 : " " }
        let cleaned = String(String.UnicodeScalarView(scalars))
        guard !cleaned.isEmpty else { return nil }
        guard cleaned.utf8.count > PendingAsk.maxContextBytes else { return cleaned }
        let ellipsis = "…"
        var kept: [Character] = []
        var bytes = ellipsis.utf8.count
        for character in cleaned.reversed() {
            bytes += character.utf8.count
            guard bytes <= PendingAsk.maxContextBytes else { break }
            kept.append(character)
        }
        var tail = String(kept.reversed())
        if let space = tail.prefix(40).firstIndex(where: \.isWhitespace) {
            tail = String(tail[tail.index(after: space)...])
        }
        return ellipsis + tail
    }
}
