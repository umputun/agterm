import AppKit
import agtermCore

extension ControlServer {
    func insertText(window: String, target: InsertTarget, text: String) async -> ControlResponse {
        let windowID: UUID
        switch resolver.resolveWindowID(window) {
        case .failure(let response): return response
        case .success(let id): windowID = id
        }
        guard let store = library.store(for: windowID) else { return Self.refused(InsertRefusal.notKey) }
        switch target {
        case .ask(let id):
            switch keyWindow(windowID) {
            case .failure(let refusal): return Self.refused(refusal.message)
            case .success(let key): return Self.insertIntoAsk(id, store: store, window: key, windowID: windowID, text: text)
            }
        case .page(let id, let submit):
            return await insertIntoPage(id, store: store, windowID: windowID, text: text, submit: submit)
        }
    }

    private func keyWindow(_ windowID: UUID) -> Result<NSWindow, InsertRefused> {
        guard let key = NSApp.keyWindow, WindowRegistry.shared.windowID(for: key) == windowID else {
            return .failure(InsertRefused(InsertRefusal.notKey))
        }
        guard actions.sessionSwitcher?.isActive != true else { return .failure(InsertRefused(InsertRefusal.switcherOpen)) }
        return .success(key)
    }

    private enum InsertablePage {
        case web(HtmlOverlayPage)
        case native(any PageFields, NSTextView)
    }

    private func insertablePage(_ id: UUID, store: AppStore, windowID: UUID) -> Result<InsertablePage, InsertRefused> {
        let key: NSWindow
        switch keyWindow(windowID) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let window): key = window
        }
        guard actions.uiActionsEnabled(for: windowID), let session = store.activeSession,
              let overlay = session.topmostHtmlOverlay, overlay.id == id, let slot = store.htmlOverlaySlot(id), slot.session === session,
              !(slot.pane.map(session.askCovers) ?? session.askCoversAnyPane) else {
            return .failure(InsertRefused(InsertRefusal.pageNotOnTop))
        }
        // drawn over the key window whoever holds first responder, and a page can take that back from its search field
        guard actions.palette?.mode == nil else { return .failure(InsertRefused(InsertRefusal.paletteOpen)) }
        switch overlay.loadState {
        case .loaded: break
        case .loading: return .failure(InsertRefused(OverlayHtmlError.pageNotLoaded))
        case .failed: return .failure(InsertRefused(OverlayHtmlError.pageFailed(overlay.loadError)))
        }
        // a native page takes text only in its own Find or file filter, or a review's note, never in the read-only text
        if let page = HtmlOverlayRegistry.shared.existing(id) as? any PageFields {
            guard page.view.window === key, page.holdsFocus else { return .failure(InsertRefused(InsertRefusal.noFocus)) }
            guard let editor = key.firstResponder as? NSTextView, page.holdsField(editor) else {
                return .failure(InsertRefused(InsertRefusal.noField))
            }
            return .success(.native(page, editor))
        }
        guard let page = HtmlOverlayRegistry.shared.existingWeb(id), page.webView.window === key, page.holdsFocus else {
            return .failure(InsertRefused(InsertRefusal.noFocus))
        }
        return .success(.web(page))
    }

    private func insertIntoPage(_ id: UUID, store: AppStore, windowID: UUID, text: String,
                                submit: Bool) async -> ControlResponse {
        guard !AskInputForm.hasForbiddenControls(text, mode: .multiline) else { return Self.refused(InsertRefusal.controlCharacters) }
        let page: HtmlOverlayPage
        switch insertablePage(id, store: store, windowID: windowID) {
        case .failure(let refusal): return Self.refused(refusal.message)
        case .success(.native(let native, let editor)):
            let inserted = Self.insert(text, into: editor, of: native)
            guard submit, inserted.ok else { return inserted }
            return Self.pressReturn(in: editor.window, modifiers: native.isNoteEditor(editor) ? .command : [])
        case .success(.web(let found)): page = found
        }
        let token = UUID().uuidString
        switch await page.preflightInsert(text, token: token) {
        case nil: return Self.refused(OverlayHtmlError.pageNoAnswer)
        case .ready: break
        case .composing: return Self.refused(InsertRefusal.composing)
        case .frame: return Self.refused(InsertRefusal.inFrame)
        case .noField: return Self.refused(InsertRefusal.noField)
        case .readOnly: return Self.refused(InsertRefusal.readOnly)
        case .oneLine: return Self.refused(InsertRefusal.oneLine)
        case .tooLong: return Self.refused(InsertRefusal.tooLong)
        }
        if let refusal = refusal(for: page, id, store: store, windowID: windowID) { return Self.refused(refusal) }
        page.webView.insertText(text)
        guard await page.verifyInsert(token: token) else { return InsertOutcome.unconfirmedResponse }
        guard submit else { return ControlResponse(ok: true) }
        if let refusal = refusal(for: page, id, store: store, windowID: windowID) { return InsertOutcome.unsubmittedResponse(refusal) }
        // a web review's other field, its list's filter, takes ⌘↵ as Return
        return Self.pressReturn(in: page.webView.window, modifiers: page.reviewPage == nil ? [] : .command)
    }

    // checked again after every wait on the page, which gives the user time to switch away
    private func refusal(for page: HtmlOverlayPage, _ id: UUID, store: AppStore, windowID: UUID) -> String? {
        switch insertablePage(id, store: store, windowID: windowID) {
        case .failure(let refusal): return refusal.message
        case .success(.web(let current)) where current === page: return nil
        case .success: return InsertRefusal.noFocus
        }
    }

    /// pressReturn presses Return in the field holding `window`'s keys, with ⌘ in a review's note, where Return alone adds
    /// a line. Nothing is read back: the page may close or navigate on it.
    static func pressReturn(in window: NSWindow?, modifiers: NSEvent.ModifierFlags = []) -> ControlResponse {
        let events = [NSEvent.EventType.keyDown, .keyUp].compactMap {
            NSEvent.keyEvent(with: $0, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window?.windowNumber ?? 0, context: nil, characters: "\r",
                             charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        }
        guard let window, events.count == 2 else { return InsertOutcome.unsubmittedResponse("no key event") }
        for event in events {
            // an editor takes ⌘↵ only as a key equivalent, which NSApplication offers before the window sends the key
            if event.type == .keyDown, modifiers.contains(.command), window.performKeyEquivalent(with: event) { continue }
            // through the window, since the file filter's `onKeyPress` never sees a key handed to its editor
            window.sendEvent(event)
        }
        return ControlResponse(ok: true)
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

    // the page's fields take one line within `TextSearch.maxQuery` UTF-16 units, as the web page's Find does; a review's
    // note takes what its editor does
    static func insert(_ text: String, into editor: NSTextView, of page: any PageFields) -> ControlResponse {
        let isNote = page.isNoteEditor(editor)
        if !isNote, AskInputForm.hasForbiddenControls(text, mode: .line) {
            return refused(text.contains(where: \.isNewline) ? InsertRefusal.oneLine : InsertRefusal.controlCharacters)
        }
        guard !editor.hasMarkedText() else { return refused(InsertRefusal.composing) }
        let range = editor.selectedRange()
        let expected = (editor.string as NSString).replacingCharacters(in: range, with: text)
        guard isNote ? askEditAllowed(editor, range: range, replacement: text, mode: .multiline)
            : (expected as NSString).length <= TextSearch.maxQuery else { return refused(InsertRefusal.tooLong) }
        editor.insertText(text, replacementRange: range)
        guard editor.string == expected, page.fieldShows(expected, in: editor) else { return InsertOutcome.unconfirmedResponse }
        return ControlResponse(ok: true)
    }

    private static func refused(_ error: String) -> ControlResponse { ControlResponse(ok: false, error: error) }
}

struct InsertRefused: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}
