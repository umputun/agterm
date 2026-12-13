import ElisCore
import Foundation

/// A `codex` pane's title against the state its last one gave (`CodexTitleState`):
/// `{"state","status":{"status","blink","autoReset"}|null}`; input `{"title","previous"?}`, null when it does not decode.
@_cdecl("elis_codex_title_status")
public func elisCodexTitleStatus(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    struct Input: Decodable {
        let title: String
        let previous: String?
    }
    struct Report: Encodable {
        let status: AgentStatus
        let blink: Bool
        let autoReset: Bool
    }
    struct Output: Encodable {
        let state: String
        let status: Report?

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(state, forKey: .state)
            try container.encode(status, forKey: .status)
        }

        private enum Keys: String, CodingKey { case state, status }
    }
    guard let input = try? JSONDecoder().decode(Input.self, from: Data(String(cString: json).utf8)) else { return strdup("null") }
    let state = CodexTitleState(title: input.title)
    let report = state.status(after: input.previous.flatMap(CodexTitleState.init(rawValue:)))
    return encoded(Output(state: state.rawValue,
                          status: report.map { Report(status: $0.status, blink: $0.blink, autoReset: $0.autoReset) }))
}
