import Foundation

/// InsertTarget is the field owner an `insert` names: a page by its `htmlOverlays[].id`, or an ask by its id.
public enum InsertTarget: Equatable, Sendable {
    case page(UUID)
    case ask(String)
}

/// InsertOutcome holds the `result.insert` value the host sends and the CLI reads.
public enum InsertOutcome {
    public static let unconfirmed = "unconfirmed"

    /// unconfirmedResponse is the refusal carrying `result.insert`.
    public static var unconfirmedResponse: ControlResponse {
        var result = ControlResult()
        result.insert = unconfirmed
        return ControlResponse(ok: false, result: result, error: "insertion unconfirmed: the field may have changed")
    }
}

/// InsertRefusal holds the texts of an `insert` refused with nothing typed.
public enum InsertRefusal {
    public static let notKey = "window is not the key window"
    public static let switcherOpen = "session switcher is open"
    public static let paletteOpen = "command palette is open"
    public static let askNotPending = "ask is not pending in this window"
    public static let askNotOnTop = "ask is not on top"
    public static let pageNotOnTop = "page is not on top"
    public static let noFocus = "field does not have focus"
    public static let noField = "no text field is focused"
    public static let readOnly = "field is read-only"
    public static let oneLine = "field takes one line"
    public static let controlCharacters = "text has control characters the field refuses"
    public static let tooLong = "text exceeds the field's limit"
    public static let inFrame = "field is in a frame"
    public static let composing = "composition in progress"
}

extension ControlDispatcher {
    func dispatchInsert(_ request: ControlRequest) async -> ControlResponse {
        let args = request.args
        guard let window = args?.window?.trimmedOrNil else {
            return ControlResponse(ok: false, error: "insert requires a window")
        }
        guard window.lowercased() != "active" else {
            return ControlResponse(ok: false, error: "insert requires a window id, not active")
        }
        let target: InsertTarget
        switch (args?.page, args?.ask) {
        case let (page?, nil):
            guard let id = UUID(uuidString: page.trimmingCharacters(in: .whitespaces)) else {
                return ControlResponse(ok: false, error: "invalid page id: \(page)")
            }
            target = .page(id)
        case let (nil, ask?):
            guard let ask = ask.trimmedOrNil else { return ControlResponse(ok: false, error: "insert requires an ask id") }
            target = .ask(ask)
        default:
            return ControlResponse(ok: false, error: "insert requires exactly one of page or ask")
        }
        guard let text = args?.text, !text.isEmpty else {
            return ControlResponse(ok: false, error: "insert requires text")
        }
        if let rejection = nulRejection(text) { return rejection }
        return await actions.insertText(window: window, target: target, text: text)
    }
}
