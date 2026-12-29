import Observation
import WebKit
import agtermCore

/// HtmlPageCalls is what a local session page's document offers through `agterm.expose`, the calls waiting on it, and the
/// events it sends through `agterm.emit`.
/// It holds the page weakly, so a waiting call never keeps a closed page's view.
@MainActor
final class HtmlPageCalls: NSObject, WKScriptMessageHandlerWithReply {
    static let handlerName = "agtermCalls"
    static let maxCalls = 64
    /// maxValueBytes bounds a handler's answer as JSON text, before it leaves the page.
    static let maxValueBytes = 1 << 20

    static func accepts(_ overlay: HtmlOverlay) -> Bool {
        guard case .file = overlay.source else { return false }
        return overlay.javascript && overlay.replicaOf == nil
    }

    typealias Slot = AppStore.HtmlOverlaySlot

    private weak var page: HtmlOverlayPage?
    // the session slot holding the page; nil for a panel, and during an undoable close, when the document still lives in
    // the registry
    private let slot: @MainActor () -> Slot?
    // method to the token of the registration that owns it, for the current document only
    private var methods: [String: String] = [:]
    private var waiting: [ObjectIdentifier: Waiter] = [:]
    private var watching = false
    private let emit: @MainActor (PageEvent, Slot) -> Void
    // the reload revision a document committed at, nil once another load starts: while the page reads as loading, this
    // tells the arriving document from the one being replaced
    private var committedRevision: Int?

    init(page: HtmlOverlayPage, slot: @escaping @MainActor () -> Slot?, emit: @escaping @MainActor (PageEvent, Slot) -> Void) {
        self.page = page
        self.slot = slot
        self.emit = emit
    }

    private func shown() -> HtmlOverlay? { slot().flatMap { AppStore.htmlOverlay(in: $0) } }

    /// offered lists the current document's registered names in sorted order.
    var offered: [String]? {
        methods.isEmpty ? nil : methods.keys.sorted()
    }

    /// call runs `call.method` in the page's current document and waits for its answer. Giving up at `deadline` does not
    /// stop the handler.
    func call(_ call: PageCall, deadline: Duration = .seconds(30)) async -> PageCallOutcome {
        guard let overlay = shown() else { return .failure(.noService, OverlayCallError.noService) }
        // WebKit can keep the previous document alive when a reload fails.
        switch overlay.loadState {
        case .loading: return .failure(.notReady, OverlayCallError.loading)
        case .failed: return .failure(.failed, overlay.loadError ?? OverlayCallError.loadFailed)
        case .loaded: break
        }
        guard let token = methods[call.method] else { return .failure(.noMethod, OverlayCallError.noMethod(call.method)) }
        guard waiting.count < Self.maxCalls else { return .failure(.busy, OverlayCallError.pageBusy(Self.maxCalls)) }
        guard let params = try? JSONEncoder().encode(call.params) else { return .failure(.invalidArgs, OverlayCallError.encodeParams) }
        let arguments: [String: Any] = ["token": token, "method": call.method, "params": String(decoding: params, as: UTF8.self),
                                        "wait": deadline / .milliseconds(1)]
        switch await answer(arguments, deadline: deadline) {
        case .failure(let code, let message): return .failure(code, message)
        case .json(let text):
            // off the main actor: an answer near the limit takes long enough to decode to stall the UI
            let value = await Task.detached { try? JSONDecoder().decode(ControlJSON.self, from: Data(text.utf8)) }.value
            return value.map(PageCallOutcome.value) ?? .failure(.failed, OverlayCallError.invalidAnswer(call.method))
        }
    }

    /// documentChanged forgets the document that is gone and answers every call waiting on it.
    func documentChanged() {
        committedRevision = nil
        methods.removeAll()
        settleAll()
    }

    func loadStarted() {
        committedRevision = nil
    }

    func documentCommitted() {
        documentChanged()
        committedRevision = page?.overlay.reloadRevision
    }

    private func settleAll() {
        for waiter in waiting.values { waiter.settle(Self.gone) }
    }

    // an undoable close changes only the model: the document lives on for an undo, so nothing else reports it
    private func watchSlot() {
        watching = !waiting.isEmpty
        guard watching else { return }
        let open = withObservationTracking { shown() != nil } onChange: { [weak self] in
            Task { @MainActor in self?.watchSlot() }
        }
        if !open { settleAll() }
    }

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame else { return replyHandler(nil, OverlayCallError.subframe) }
        let body = message.body as? [String: Any]
        if let body, let event = body["event"] {
            let refusal = send(event, data: body["data"])
            return replyHandler(refusal == nil ? true : nil, refusal)
        }
        guard let token = body?["token"] as? String, let names = body?["names"] as? [String] else {
            return replyHandler(nil, OverlayCallError.invalidRegistration)
        }
        // no names is a removal, which leaves a later registration of the same names alone
        if names.isEmpty {
            methods = methods.filter { $0.value != token }
            return replyHandler(true, nil)
        }
        // String equality is canonical, so two names JavaScript tells apart can still be one here
        guard Set(names).count == names.count, names.allSatisfy({ methods[$0] == nil || methods[$0] == token }) else {
            return replyHandler(nil, OverlayCallError.duplicateMethod)
        }
        for name in names { methods[name] = token }
        replyHandler(true, nil)
    }

    // answers why nothing was emitted, nil once the event is out
    private func send(_ event: Any, data: Any?) -> String? {
        guard let slot = slot(), let overlay = AppStore.htmlOverlay(in: slot), isCurrent(overlay) else { return OverlayCallError.gone }
        guard let name = event as? String else { return PageEventError.invalidName.message }
        guard data == nil || data is String else { return PageEventError.invalidData.message }
        switch PageEvent.parse(name: name, json: data as? String) {
        case .failure(let refusal): return refusal.message
        case .success(let event):
            emit(event, slot)
            return nil
        }
    }

    // a page may emit while it still loads, but a document a reload is replacing, or left by a failed one, may not
    private func isCurrent(_ overlay: HtmlOverlay) -> Bool {
        switch overlay.loadState {
        case .loaded: true
        case .loading: committedRevision == overlay.reloadRevision
        case .failed: false
        }
    }

    private enum Answer {
        case json(String)
        case failure(ControlErrorCode, String)
    }

    private static let gone = Answer.failure(.gone, OverlayCallError.gone)

    private func answer(_ arguments: [String: Any], deadline: Duration) async -> Answer {
        let waiter = Waiter()
        waiting[ObjectIdentifier(waiter)] = waiter
        defer { waiting[ObjectIdentifier(waiter)] = nil }
        if !watching { watchSlot() }
        return await withCheckedContinuation { continuation in
            waiter.begin(continuation, deadline: deadline)
            invoke(arguments, for: waiter)
        }
    }

    // not async, so no suspended frame holds the web view
    private func invoke(_ arguments: [String: Any], for waiter: Waiter) {
        guard let webView = page?.webView else { return waiter.settle(Self.gone) }
        // this passes a user gesture to the page, which is fine only while `accepts` admits local pages alone: control-api.md
        webView.callAsyncJavaScript("return await window.__agtermInvoke(token, method, params, wait)", arguments: arguments,
                                    in: nil, in: .page) { [weak self, weak waiter] result in
            // the dispatcher reports every failure of its own, so an error here is the document going away
            guard self?.shown() != nil, let reply = (try? result.get()) as? [String: String] else { waiter?.settle(Self.gone); return }
            if let json = reply["json"] { waiter?.settle(.json(json)); return }
            waiter?.settle(.failure(reply["code"].map(ControlErrorCode.init(rawValue:)) ?? .failed, reply["error"] ?? OverlayCallError.failed))
        }
    }

    /// Waiter answers one call once, with whichever comes first.
    @MainActor
    private final class Waiter {
        private var continuation: CheckedContinuation<Answer, Never>?
        private var timer: Task<Void, Never>?

        func begin(_ continuation: CheckedContinuation<Answer, Never>, deadline: Duration) {
            self.continuation = continuation
            timer = Task { [weak self] in
                guard (try? await Task.sleep(for: deadline)) != nil else { return }
                self?.settle(.failure(.timeout, OverlayCallError.timeout))
            }
        }

        func settle(_ answer: Answer) {
            timer?.cancel()
            continuation?.resume(returning: answer)
            continuation = nil
        }
    }
}

extension HtmlPageCalls {
    /// members is the `expose` and `emit` the helper script adds to `window.agterm`, with the dispatcher `invoke` calls. The
    /// token keeps a late call from a replaced handler; `encode` bounds the answer and rejects what JSON cannot carry, except undefined.
    static let members = """
        (() => {
          const handler = window.webkit.messageHandlers.\(handlerName);
          const methods = new Map();
          const groups = new Map();
          const waiting = new Map();
          const oversized = new Error('the answer is larger than \(maxValueBytes) bytes');
          const plain = (value) => {
            if (value === null || typeof value !== 'object') return false;
            const proto = Object.getPrototypeOf(value);
            return proto === null || Object.getPrototypeOf(proto) === null;
          };
          const named = (name) => typeof name === 'string' && name !== '' && !/[\\s.:\\p{Cc}\\p{Cf}\\p{Cs}]/u.test(name);
          const expose = async (group, handlers) => {
            if (!named(group)) throw new TypeError('expose: the group needs a name without spaces, dots or colons');
            const entries = plain(handlers) ? Object.entries(handlers) : [];
            if (entries.length === 0) throw new TypeError('expose: pass a plain object of functions');
            for (const [name, run] of entries) {
              if (!named(name) || typeof run !== 'function') throw new TypeError(`expose: ${group}.${name} is not a named function`);
              if (methods.has(`${group}.${name}`)) throw new Error(`expose: ${group}.${name} is already registered`);
            }
            const token = crypto.getRandomValues(new Uint32Array(4)).join('-');
            const names = entries.map(([name]) => `${group}.${name}`);
            const drop = () => {
              if (groups.delete(token)) for (const name of names) methods.delete(name);
            };
            groups.set(token, names);
            for (const [name, run] of entries) methods.set(`${group}.${name}`, {token, run: (params) => run.call(handlers, params)});
            try {
              await handler.postMessage({token, names});
            } catch (error) {
              drop();
              throw error;
            }
            return async () => {
              drop();
              await handler.postMessage({token, names: []});
            };
          };
          // back can bring a document back alive, after agterm forgot what it had registered
          addEventListener('pageshow', (event) => {
            if (event.persisted) for (const [token, names] of groups) handler.postMessage({token, names}).catch(() => {});
          });
          const encode = (value) => {
            const above = new Set();
            let length = 0;
            const sized = (text) => {
              length += text.length;
              if (length > \(maxValueBytes)) throw oversized;
              return text;
            };
            const write = (value) => {
              if (value === undefined) return sized('null');
              if (value === null || typeof value === 'boolean' || Number.isFinite(value)) return sized(JSON.stringify(value));
              if (typeof value === 'string') {
                if (value.length > \(maxValueBytes)) throw oversized;
                return sized(JSON.stringify(value));
              }
              const list = Array.isArray(value);
              if (!list && !plain(value)) throw new TypeError('the answer holds a value that is not JSON');
              if (above.has(value)) throw new TypeError('the answer refers to itself');
              above.add(value);
              sized('[]');
              const parts = [];
              const add = (key, item) => {
                if (parts.length > 0) sized(',');
                parts.push(key + write(item));
              };
              if (list) for (let i = 0; i < value.length; i += 1) add('', value[i]);
              else for (const key of Object.keys(value)) {
                const item = value[key];
                if (item !== undefined) add(sized(JSON.stringify(key) + ':'), item);
              }
              above.delete(value);
              return list ? `[${parts.join(',')}]` : `{${parts.join(',')}}`;
            };
            const json = write(value);
            if (new TextEncoder().encode(json).length > \(maxValueBytes)) throw oversized;
            return json;
          };
          // the length check only saves sending text agterm would refuse; the limits themselves are agterm's
          const emit = async (event, data) => {
            if (typeof event !== 'string') throw new TypeError('emit: pass an event name, such as comments.changed');
            const body = {event};
            if (data !== undefined) {
              body.data = JSON.stringify(data);
              if (body.data === undefined) throw new TypeError('emit: the data is not JSON');
              if (body.data.length > \(PageEvent.maxBytes)) throw new Error('\(PageEventError.tooLarge.message)');
            }
            await handler.postMessage(body);
          };
          const describe = (error) => {
            try {
              return String(error instanceof Error ? error.message : error).slice(0, 1000);
            } catch {
              return 'the handler failed';
            }
          };
          const invoke = async (token, method, params) => {
            const entry = methods.get(method);
            if (!entry || entry.token !== token) return {code: 'no_method', error: `${method} is no longer registered`};
            try {
              return {json: encode(await entry.run(JSON.parse(params)))};
            } catch (error) {
              return {code: error === oversized ? 'too_large' : 'failed', error: describe(error)};
            }
          };
          Object.defineProperty(window, '__agtermInvoke', {value: (token, method, params, wait) => {
            // held until it settles or its caller's deadline passes: WebKit fails a call whose promise was collected, which
            // would read as a lost document.
            const now = performance.now();
            for (const [answer, until] of waiting) if (until <= now) waiting.delete(answer);
            if (waiting.size >= \(maxCalls)) return {code: 'busy', error: 'the page has \(maxCalls) calls unfinished'};
            const answer = invoke(token, method, params);
            const done = () => waiting.delete(answer);
            waiting.set(answer, now + wait);
            answer.then(done, done);
            return answer;
          }});
          return {expose, emit};
        })()
        """
}
