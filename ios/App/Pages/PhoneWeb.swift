import agtermCore
import UIKit
import WebKit

/// HtmlPhonePage holds what only the phone adds to a page: the guard that keeps files out and the viewport an authored
/// page without one gets.
enum HtmlPhonePage {
    /// textGuardScript keeps a sidebar panel's fields from taking text, as the Mac's never takes the keyboard: a field
    /// that gains focus loses it before the keyboard rises, and pastes and drops land nowhere.
    static let textGuardScript = """
    (() => {
      const typed = 'input:not([type=button]):not([type=submit]):not([type=reset]):not([type=checkbox])' +
        ':not([type=radio]):not([type=range]):not([type=color]):not([type=file]):not([type=image]), textarea';
      const editable = (node) => node instanceof Element && (node.isContentEditable || node.matches(typed));
      window.addEventListener('focusin', (event) => {
        const target = event.composedPath()[0];
        if (editable(target)) target.blur();
      }, true);
      for (const kind of ['paste', 'drop', 'beforeinput']) {
        window.addEventListener(kind, (event) => { if (event.composedPath().some(editable)) event.preventDefault(); }, true);
      }
    })();
    """

    /// fileGuardScript keeps a page and its frames from taking files: a clicked file input opens nothing, a dropped file
    /// lands nowhere and a pasted one is dropped. Element drags inside the page still work. Before iOS 18.4, which refuses
    /// the picker natively, the click guard is best effort: a page's own `showPicker()` and an input in a closed shadow
    /// root get past it.
    static let fileGuardScript = """
    (() => {
      const stop = (event) => { event.preventDefault(); event.stopImmediatePropagation(); };
      const carriesFiles = (event) => !!event.dataTransfer && Array.from(event.dataTransfer.types || []).includes('Files');
      // the composed path reaches an input inside a shadow root, which retargets the event to its host
      window.addEventListener('click', (event) => {
        if (event.composedPath().some((node) => node instanceof HTMLInputElement && node.type === 'file')) stop(event);
      }, true);
      // a canceled dragover would accept the drop, so the page's own handlers are only kept from seeing it
      for (const type of ['dragenter', 'dragover']) {
        window.addEventListener(type, (event) => { if (carriesFiles(event)) event.stopImmediatePropagation(); }, true);
      }
      window.addEventListener('drop', (event) => { if (carriesFiles(event)) stop(event); }, true);
      window.addEventListener('paste', (event) => {
        const items = event.clipboardData ? Array.from(event.clipboardData.items) : [];
        if (items.some((item) => item.kind === 'file')) stop(event);
      }, true);
    })();
    """

    /// viewportScript gives a page the author wrote without a viewport tag the device width, after its head is parsed.
    static let viewportScript = """
    (() => {
      if (document.querySelector('meta[name="viewport"]')) return;
      const meta = document.createElement('meta');
      meta.name = 'viewport';
      meta.content = 'width=device-width, initial-scale=1';
      (document.head || document.documentElement).appendChild(meta);
    })();
    """

    /// authoredDocument is a page whose HTML the user wrote rather than one of agterm's builders, which carry a viewport.
    static func authoredDocument(_ source: HtmlSource) -> Bool {
        switch source {
        case .file, .document, .replica(_, .html), .replica(_, .document): true
        default: false
        }
    }
}

/// PhoneBrowser hands a page's links to the phone's browser after the user agreed on a sheet over the page.
@MainActor
struct PhoneBrowser: HtmlBrowser {
    func confirm(_ url: URL, over webView: WKWebView, _ done: @escaping (Bool) -> Void) -> (() -> Void)? {
        webView.confirm("Open in browser?", url, done)
    }

    func open(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { return false }
        UIApplication.shared.open(url)
        return true
    }
}

/// PhoneSharing copies a page's link; the phone has no file manager to reveal a file in.
@MainActor
struct PhoneSharing: HtmlSharing {
    func reveal(_: URL) {}

    func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}

/// PhoneBrowserStore is the one saved browser store every `--persistent` page on the phone shares, kept by an id in the
/// app's defaults.
@MainActor
enum PhoneBrowserStore {
    private static let key = "browserProfile"

    static func storage(persistent: Bool) -> HtmlOverlayPage.Storage {
        guard persistent else { return .ready(.nonPersistent()) }
        let defaults = UserDefaults.standard
        let id = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: key)
        return .ready(WKWebsiteDataStore(forIdentifier: id))
    }
}

extension UIColor {
    /// init takes `#rrggbb`; nil for anything else.
    convenience init?(agtermHex hex: String?) {
        guard let hex, hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255,
                  alpha: 1)
    }
}

extension UIView {
    /// confirm shows the whole of `url` and asks whether to open it. Return picks Cancel, which a SwiftUI alert has no way
    /// to ask for. The closure it returns takes the question down as declined; nil when there is nothing to present on.
    func confirm(_ title: String, _ url: URL, _ done: @escaping (Bool) -> Void) -> (() -> Void)? {
        guard let presenter = nearestController else { return nil }
        var answered = false
        let answer: (Bool) -> Void = { value in
            guard !answered else { return }
            answered = true
            done(value)
        }
        let alert = UIAlertController(title: title, message: url.absoluteString, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in answer(false) })
        alert.addAction(UIAlertAction(title: "Open", style: .default) { _ in answer(true) })
        alert.preferredAction = alert.actions.first
        presenter.present(alert, animated: true)
        return { [weak alert] in
            alert?.dismiss(animated: false)
            answer(false)
        }
    }

    /// nearestController is the view controller whose view holds this one, for presenting a sheet over it.
    var nearestController: UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let controller = next as? UIViewController { return controller }
            responder = next
        }
        return nil
    }
}

extension TerminalScreen {
    /// pageTheme is the terminal's own colors as a page sees them; `background` replaces the terminal background.
    /// In the phone's own look a page's `background` takes the iOS colors readable on it instead.
    func pageTheme(background: String?) -> HtmlOverlayTheme {
        if hostDark == nil, background.flatMap({ UIColor(agtermHex: $0) }) != nil {
            return .phone(background: background, dark: systemDark)
        }
        let colors = terminal.defaultColors()
        let hex = { (value: UInt32) in String(format: "#%06x", value & 0xFFFFFF) }
        let shown = background.flatMap { UIColor(agtermHex: $0) != nil ? $0 : nil } ?? hex(colors.background)
        let rgb = UIColor(agtermHex: shown) ?? .black
        var (red, green, blue): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
        rgb.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return HtmlOverlayTheme(background: shown, foreground: hex(colors.foreground),
                                sidebarBackground: look.sidebarBackground ?? look.background,
                                dark: ThemeBrightness.isDark(red: Double(red), green: Double(green), blue: Double(blue)),
                                palette: colors.palette.map(hex))
    }
}
