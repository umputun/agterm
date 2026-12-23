import WebKit
import agtermCore

extension HtmlOverlayPage {
    /// InsertCheck is what the page answered about its focused field, or nil when it did not answer in time.
    enum InsertCheck: String {
        case ready, composing, frame, noField, readOnly, oneLine, tooLong
    }

    // a world of its own: the page cannot see the field state kept between the two steps, or fake the events counted
    static let insertWorld = WKContentWorld.world(name: "agterm-insert")

    // the web view answers hasMarkedText with NO, so the page tracks its own compositions;
    // agtermInsert starts as an own property, or a page element of that id or name is what the preflight reads
    static let compositionScript = """
        globalThis.agtermInsert = null;
        let composing = false;
        addEventListener('compositionstart', e => { if (e.isTrusted) composing = true; }, true);
        addEventListener('compositionend', e => { if (e.isTrusted) composing = false; }, true);
        globalThis.agtermComposing = () => composing;
        const report = () => {
            const field = document.activeElement;
            const state = !document.hasFocus() || field instanceof HTMLIFrameElement ? 'unknown'
                : composing ? 'composing'
                : field instanceof HTMLInputElement || field instanceof HTMLTextAreaElement || field?.isContentEditable
                    ? 'editing' : 'page';
            globalThis.webkit?.messageHandlers?.agtermKeyboard?.postMessage(state);
        };
        for (const type of ['focus', 'blur', 'focusin', 'focusout', 'compositionstart', 'compositionend', 'pageshow']) {
            addEventListener(type, e => { if (e.isTrusted) report(); }, true);
        }
        report();
        """

    // a refusal between the two steps never reaches verify, so a kept field lets go of the text by itself as well;
    // through Document.prototype: a named element (<img name="activeElement">) shadows document's own properties
    private static let focusedScript = """
        const drop = state => {
            clearTimeout(state.timer);
            state.node.removeEventListener('input', state.listener);
            if (globalThis.agtermInsert === state) globalThis.agtermInsert = null;
        };
        const active = (proto, root) => Object.getOwnPropertyDescriptor(proto, 'activeElement').get.call(root);
        let node = active(Document.prototype, document);
        while (node && node.shadowRoot && active(ShadowRoot.prototype, node.shadowRoot)) {
            node = active(ShadowRoot.prototype, node.shadowRoot);
        }
        """

    private static let preflightScript = focusedScript + """
        if (globalThis.agtermComposing && globalThis.agtermComposing()) return 'composing';
        if (node instanceof HTMLIFrameElement || node instanceof HTMLFrameElement) return 'frame';
        const area = node instanceof HTMLTextAreaElement;
        if (!area && !(node instanceof HTMLInputElement)) return 'noField';
        if (node.readOnly || node.disabled) return 'readOnly';
        const start = node.selectionStart, end = node.selectionEnd;
        if (typeof start !== 'number' || typeof end !== 'number') return 'noField';
        if (!area && /[\\r\\n]/.test(text)) return 'oneLine';
        const value = node.value;
        if (node.maxLength >= 0 && value.length - (end - start) + text.length > node.maxLength) return 'tooLong';
        if (globalThis.agtermInsert) drop(globalThis.agtermInsert);
        const state = {token, node, expected: value.slice(0, start) + text + value.slice(end), typed: false};
        state.listener = e => { if (e.isTrusted) state.typed = true; };
        node.addEventListener('input', state.listener);
        state.timer = setTimeout(() => drop(state), 15000);
        globalThis.agtermInsert = state;
        return 'ready';
        """

    private static let verifyScript = focusedScript + """
        const state = globalThis.agtermInsert;
        if (!state || state.token !== token) return 'lost';
        drop(state);
        return node === state.node && state.typed && state.node.value === state.expected ? 'confirmed' : 'changed';
        """

    /// preflightInsert checks the main frame's focused field can take `text` whole and keeps it for `verifyInsert`.
    func preflightInsert(_ text: String, token: String, deadline: Duration = .seconds(5)) async -> InsertCheck? {
        let value = await evaluateInsert(Self.preflightScript, arguments: ["text": text, "token": token], deadline: deadline)
        return value.flatMap(InsertCheck.init(rawValue:))
    }

    func verifyInsert(token: String, deadline: Duration = .seconds(5)) async -> Bool {
        await evaluateInsert(Self.verifyScript, arguments: ["token": token], deadline: deadline) == "confirmed"
    }

    private func evaluateInsert(_ script: String, arguments: [String: Any], deadline: Duration) async -> String? {
        await withCheckedContinuation { continuation in
            let once = ReadOnce()
            let timer = Task { @MainActor in
                guard (try? await Task.sleep(for: deadline)) != nil, once.claim() else { return }
                continuation.resume(returning: nil)
            }
            webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: Self.insertWorld) { result in
                timer.cancel()
                guard once.claim() else { return }
                continuation.resume(returning: (try? result.get()) as? String)
            }
        }
    }
}
