import AppKit
import WebKit
import agtermCore

/// HtmlOverlayFiles is what one drop or paste hands an accepting page: paths valid where its bridge runs, and for a
/// drop the viewport point it landed on, in CSS pixels.
struct HtmlOverlayFiles: Equatable {
    enum Kind: String {
        case drop, paste
    }

    let paths: [String]
    let kind: Kind
    let point: CGPoint?

    var payload: [String: Any] {
        var payload: [String: Any] = ["paths": paths, "kind": kind.rawValue]
        if let point {
            payload["x"] = Double(point.x)
            payload["y"] = Double(point.y)
        }
        return payload
    }
}

/// HtmlOverlayFileDrop hands a page opened with `--accept-files` the paths of its drops and pastes, never their
/// contents, through a reply the page keeps pending: script evaluated there would lend the page a user gesture.
@MainActor
final class HtmlOverlayFileDrop {
    /// copy places `offer` where the page's bridge runs: the origin of session `row` when `viaOrigin`, else this Mac.
    static var copy: @MainActor (_ offer: PasteOffer, _ row: UUID, _ viaOrigin: Bool) async -> Result<[String], PasteFailure> = { _, _, _ in
        .failure(PasteFailure("paste is not available yet"))
    }
    static var refuse: @MainActor (_ reason: String, _ row: UUID) -> Void = { _, _ in NSSound.beep() }
    static let handlerName = "agtermFiles"
    static let notReady = "the page isn't ready to receive files"
    private static let changed = "document changed"

    // the first wait arms at DOMContentLoaded, once deferred and module scripts have registered their listeners, in
    // the capture phase so a page stopping that event cannot suppress it. A page back from the history cache may
    // never see its old reply settle, so a wait from before a pagehide is ignored and the persisted pageshow arms
    // a fresh one
    static let script = """
        (() => {
          const handler = window.webkit.messageHandlers.\(handlerName);
          let loop = 0;
          const arm = () => {
            const mine = ++loop;
            handler.postMessage(null).then((files) => {
              if (mine !== loop) return;
              window.dispatchEvent(new CustomEvent('agterm:files', {detail: files}));
              arm();
            }, (error) => {
              if (mine === loop && error.message === '\(changed)') arm();
            });
          };
          window.addEventListener('pagehide', () => { loop++; });
          window.addEventListener('pageshow', (event) => { if (event.persisted) arm(); });
          window.addEventListener('DOMContentLoaded', arm, {once: true, capture: true});
        })();
        """

    private let pageID: UUID
    private weak var store: AppStore?
    private let viaOrigin: Bool
    private var wait: (@MainActor @Sendable (Any?, String?) -> Void)?
    // a gesture answers only the wait that admitted it, so whatever ends or replaces that wait moves this on
    private var generation = 0
    private var busy = false
    private var closed = false

    init(pageID: UUID, store: AppStore, viaOrigin: Bool) {
        self.pageID = pageID
        self.store = store
        self.viaOrigin = viaOrigin
    }

    var ready: Bool { wait != nil && !busy && !closed }

    /// admits follows the pane rule without reading image data, so it can answer every drag hover.
    static func admits(_ pasteboard: NSPasteboard) -> Bool {
        GhosttyCallbacks.offersFiles(pasteboard)
            || !GhosttyCallbacks.hasPasteboardText(pasteboard) && pasteboard.availableType(from: [.png, .tiff]) != nil
    }

    func install(on controller: WKUserContentController) {
        let handler = HtmlOverlayFileWait()
        handler.drop = self
        controller.addScriptMessageHandler(handler, contentWorld: .page, name: Self.handlerName)
    }

    var userScript: WKUserScript {
        WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }

    /// take answers whether the gesture is accepted; its paths reach the page only once the copy answers.
    func take(_ offer: PasteOffer, kind: HtmlOverlayFiles.Kind, point: CGPoint?) -> Bool {
        switch offer.action {
        case .urls where !offer.fileURLs.isEmpty, .image: break
        default:
            NSSound.beep()
            return false
        }
        guard let store, let row = store.htmlOverlaySlot(pageID)?.session.id else { return false }
        // the listener arms before the load finishes, so a ready page can still be behind its loading screen
        guard ready, store.htmlOverlay(withID: pageID)?.awaitsFirstContent != true else {
            Self.refuse(Self.notReady, row)
            return false
        }
        busy = true
        let started = generation
        let viaOrigin = viaOrigin
        Task {
            let result = await Self.copy(offer, row, viaOrigin)
            guard started == generation else { return }
            busy = false
            switch result {
            case .success(let paths): deliver(HtmlOverlayFiles(paths: paths, kind: kind, point: point))
            case .failure(let failure): Self.refuse(failure.reason, row)
            }
        }
        return true
    }

    fileprivate func arm(mainFrame: Bool, reply: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard mainFrame else { return reply(nil, "requests from frames are refused") }
        guard !closed else { return reply(nil, "page closed") }
        retire(Self.changed)
        wait = reply
    }

    func documentChanged() {
        retire(Self.changed)
    }

    // the document survives a remount, so its wait stays
    func detached() {
        generation += 1
        busy = false
    }

    func close() {
        retire("page closed")
        closed = true
    }

    private func deliver(_ files: HtmlOverlayFiles) {
        guard let reply = wait else { return }
        wait = nil
        reply(files.payload, nil)
    }

    private func retire(_ reason: String) {
        generation += 1
        busy = false
        let previous = wait
        wait = nil
        previous?(nil, reason)
    }
}

/// HtmlOverlayFileWait receives an accepting page's waits. WebKit keeps it strongly, so it holds the drop weakly.
@MainActor
private final class HtmlOverlayFileWait: NSObject, WKScriptMessageHandlerWithReply {
    weak var drop: HtmlOverlayFileDrop?

    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let drop else { return replyHandler(nil, "page closed") }
        drop.arm(mainFrame: message.frameInfo.isMainFrame, reply: replyHandler)
    }
}
