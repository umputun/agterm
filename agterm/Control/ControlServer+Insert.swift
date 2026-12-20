import AppKit
import agtermCore

extension ControlServer {
    func insertText(window: String, target: InsertTarget, text: String) async -> ControlResponse {
        let windowID: UUID
        switch resolver.resolveWindowID(window) {
        case .failure(let response): return response
        case .success(let id): windowID = id
        }
        guard let key = NSApp.keyWindow, WindowRegistry.shared.windowID(for: key) == windowID,
              let store = library.store(for: windowID) else { return Self.refused(InsertRefusal.notKey) }
        guard actions.sessionSwitcher?.isActive != true else { return Self.refused(InsertRefusal.switcherOpen) }
        switch target {
        case .ask(let id): return Self.insertIntoAsk(id, store: store, window: key, windowID: windowID, text: text)
        case .page: return ControlResponse(ok: false, error: ControlActionsUnsupported.message("insert --page"))
        }
    }

    /// insertIntoAsk runs after the key-window check: `window` is the key window registered as `windowID`.
    static func insertIntoAsk(_ askID: String, store: AppStore, window: NSWindow, windowID: UUID,
                              text: String) -> ControlResponse {
        let draft: () -> String?
        if let pick = PickRegistry.shared.controller(for: windowID), pick.pendingAsk?.id == askID {
            draft = { pick.askDraft?.text }
        } else if let session = store.workspaces.lazy.flatMap(\.sessions).first(where: { $0.askPending?.id == askID }) {
            guard let catcher = AskKeyCatcher.KeyCatcherView.sessionCatchers.object(forKey: session.id as NSUUID),
                  catcher.window === window, let input = catcher.sessionInput, input.askID == askID,
                  input.ownsInput(in: window) else { return Self.refused(InsertRefusal.askNotOnTop) }
            draft = { session.askDraft?.text }
        } else {
            return Self.refused(InsertRefusal.askNotPending)
        }
        guard let editor = window.firstResponder as? NSTextView,
              AskEditorBox.box(holding: editor)?.askID == askID else { return Self.refused(InsertRefusal.noFocus) }
        guard !editor.hasMarkedText() else { return Self.refused(InsertRefusal.composing) }
        let mode: ControlAskInputMode = editor is AskTextView ? .multiline : .line
        if AskInputForm.hasForbiddenControls(text, mode: mode) {
            return Self.refused(mode == .line && text.contains(where: \.isNewline) ? InsertRefusal.oneLine : InsertRefusal.controlCharacters)
        }
        let range = editor.selectedRange()
        guard askEditAllowed(editor, range: range, replacement: text, mode: mode) else { return Self.refused(InsertRefusal.tooLong) }
        let expected = (editor.string as NSString).replacingCharacters(in: range, with: text)
        editor.insertText(text, replacementRange: range)
        guard editor.string == expected, draft() == expected else { return InsertOutcome.unconfirmedResponse }
        return ControlResponse(ok: true)
    }

    private static func refused(_ error: String) -> ControlResponse { ControlResponse(ok: false, error: error) }
}
