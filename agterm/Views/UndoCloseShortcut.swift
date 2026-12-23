import AppKit

@MainActor
enum UndoCloseShortcut {
    /// Whether `responder` keeps the chord for its own undo: a native text field or a focused HTML page.
    /// No session is passed, so a page that merely covers the session while focus is elsewhere does not.
    static func yieldsChord(to responder: NSResponder?) -> Bool {
        responder is NSText || AppActions.htmlPageOwnsKeys(responder: responder, session: nil)
    }
}
