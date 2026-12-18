import WebKit
import agtermCore

extension HtmlOverlayPage {
    enum DocumentRead: Equatable {
        case read(ControlPageDocument)
        case tooLarge(Int)
        case noAnswer
        case failed
    }

    // a world of its own: the page's scripts cannot see or replace the reader, and no page code runs during the read,
    // so none can inherit the user gesture native evaluation carries
    private static let readWorld = WKContentWorld.world(name: "agterm-read")

    // through the prototypes' getters: a named element (<form name="body">) shadows document's own properties even
    // in an isolated world
    private static let readScript = """
        const get = (proto, name, target) => Object.getOwnPropertyDescriptor(proto, name).get.call(target);
        const root = get(Document.prototype, 'documentElement', document);
        const page = get(Document.prototype, 'body', document);
        const body = text ? (page ? get(HTMLElement.prototype, 'innerText', page) : '')
            : (root ? get(Element.prototype, 'outerHTML', root) : '');
        const bytes = new TextEncoder().encode(body).length;
        return {url: get(Document.prototype, 'URL', document), title: get(Document.prototype, 'title', document), bytes,
            body: bytes > max ? null : body};
        """

    /// readDocument reads the main frame's address, title and HTML, or its rendered text, in one evaluation, so the
    /// address names the document read even while a load is pending. A page that does not answer within `deadline`
    /// is given up on, since the control socket waits on the reply.
    func readDocument(visibleText: Bool, deadline: Duration = .seconds(5)) async -> DocumentRead {
        let source = overlay.source
        return await withCheckedContinuation { continuation in
            let once = ReadOnce()
            let timer = Task { @MainActor in
                guard (try? await Task.sleep(for: deadline)) != nil, once.claim() else { return }
                continuation.resume(returning: .noAnswer)
            }
            // the callback form, so a page that never answers keeps no task holding it after the deadline
            webView.callAsyncJavaScript(Self.readScript, arguments: ["text": visibleText, "max": ControlPageDocument.maxBytes],
                                        in: nil, in: Self.readWorld) { result in
                timer.cancel()
                guard once.claim() else { return }
                continuation.resume(returning: Self.documentRead(try? result.get(), source: source, visibleText: visibleText))
            }
        }
    }

    private static func documentRead(_ value: Any?, source: HtmlSource, visibleText: Bool) -> DocumentRead {
        guard let reply = value as? [String: Any], let url = reply["url"] as? String,
              let bytes = (reply["bytes"] as? NSNumber)?.intValue, let address = address(of: url, source: source) else { return .failed }
        guard let body = reply["body"] as? String else { return .tooLarge(bytes) }
        let title = (reply["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return .read(ControlPageDocument(page: address, title: title, html: visibleText ? nil : body, text: visibleText ? body : nil))
    }

    // the address `tree` reports: a file page names its file, which WebKit shows as about:blank when it loaded the
    // text, and a replica as the path on the Mac that opened it
    private static func address(of documentURL: String, source: HtmlSource) -> String? {
        if source.kind == .url { return documentURL }
        if let url = URL(string: documentURL), url.isFileURL || url.scheme == HtmlSource.replicaScheme { return url.path }
        switch source {
        case .file(let path, _), .replica(let path, _): return path
        default: return nil
        }
    }
}

@MainActor
private final class ReadOnce {
    private var done = false

    func claim() -> Bool {
        defer { done = true }
        return !done
    }
}
