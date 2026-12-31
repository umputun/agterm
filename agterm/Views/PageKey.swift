import AppKit
import WebKit
import agtermCore

/// PageKey offers a shortcut agterm holds back to a page opened with `--page-keys-first`. WebKit reports a real press as
/// used when it only moved the selection, so the page gets a script-made `keydown` and the press itself never reaches it.
@MainActor
enum PageKey {
    private static let world = WKContentWorld.world(name: "agterm-keys")

    // a frame of another origin hides its document: its press counts as unused, never as its parent's key
    private static let script = """
        let doc = document, at = doc.activeElement;
        for (;;) {
          if (at?.shadowRoot?.activeElement) {
            at = at.shadowRoot.activeElement;
          } else if (at && /^i?frame$/i.test(at.localName)) {
            if (!at.contentDocument) return false;
            doc = at.contentDocument;
            at = doc.activeElement;
          } else break;
        }
        const view = doc.defaultView;
        const event = new view.KeyboardEvent('keydown', {...init, view, bubbles: true, cancelable: true, composed: true});
        return !(at ?? doc.documentElement ?? doc).dispatchEvent(event);
        """

    /// ask answers whether the page cancelled `event`; a page that cannot be asked did not.
    static func ask(_ webView: WKWebView, _ event: NSEvent, answer: @escaping @MainActor (Bool) -> Void) {
        webView.callAsyncJavaScript(script, arguments: ["init": fields(of: event)], in: nil, in: world) { result in
            answer((try? result.get()) as? Bool == true)
        }
    }

    private static func fields(of event: NSEvent) -> [String: Any] {
        let mods = event.modifierFlags
        let special = named[event.keyCode]
        // Control turns `characters` into a control code, which no page expects in `key`
        let typed = (mods.contains(.control) ? event.charactersIgnoringModifiers : event.characters) ?? ""
        let base = event.menuChord?.key ?? ""
        let legacy = special?.legacy ?? legacyCode(base)
        return [
            "key": special?.key ?? typed, "code": special?.code ?? code(of: event.keyCode), "keyCode": legacy, "which": legacy,
            "location": mods.contains(.numericPad) && special?.code.hasPrefix("Arrow") != true ? 3 : 0, "repeat": event.isARepeat,
            "metaKey": mods.contains(.command), "ctrlKey": mods.contains(.control),
            "altKey": mods.contains(.option), "shiftKey": mods.contains(.shift),
        ]
    }

    private static func code(of keyCode: UInt16) -> String {
        if let name = keypad[keyCode] { return "Numpad" + name }
        guard let key = latinKey(forKeyCode: keyCode), let scalar = key.unicodeScalars.first else { return "" }
        if let symbol = symbols[key] { return symbol.code }
        return (scalar.properties.isAlphabetic ? "Key" : "Digit") + key.uppercased()
    }

    // `keyCode` follows the character on the active layout, as WebKit's own does; hotkey libraries still read it
    private static func legacyCode(_ base: String) -> Int {
        if let symbol = symbols[base] { return symbol.legacy }
        guard base.count == 1, let ascii = base.uppercased().first?.asciiValue else { return 0 }
        return Int(ascii)
    }

    private static let symbols: [String: (code: String, legacy: Int)] = [
        "=": ("Equal", 187), "-": ("Minus", 189), "[": ("BracketLeft", 219), "]": ("BracketRight", 221),
        "'": ("Quote", 222), ";": ("Semicolon", 186), "\\": ("Backslash", 220), ",": ("Comma", 188),
        "/": ("Slash", 191), ".": ("Period", 190), "`": ("Backquote", 192),
    ]

    private static let keypad: [UInt16: String] = [
        65: "Decimal", 67: "Multiply", 69: "Add", 75: "Divide", 78: "Subtract", 81: "Equal",
        82: "0", 83: "1", 84: "2", 85: "3", 86: "4", 87: "5", 88: "6", 89: "7", 91: "8", 92: "9",
    ]

    private static let named: [UInt16: (key: String, code: String, legacy: Int)] = {
        var keys: [UInt16: (key: String, code: String, legacy: Int)] = [
            36: ("Enter", "Enter", 13), 76: ("Enter", "NumpadEnter", 13), 48: ("Tab", "Tab", 9), 49: (" ", "Space", 32),
            51: ("Backspace", "Backspace", 8), 53: ("Escape", "Escape", 27), 117: ("Delete", "Delete", 46),
            115: ("Home", "Home", 36), 119: ("End", "End", 35), 116: ("PageUp", "PageUp", 33), 121: ("PageDown", "PageDown", 34),
            123: ("ArrowLeft", "ArrowLeft", 37), 126: ("ArrowUp", "ArrowUp", 38),
            124: ("ArrowRight", "ArrowRight", 39), 125: ("ArrowDown", "ArrowDown", 40),
        ]
        let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for (index, code) in functionKeys.enumerated() { keys[code] = ("F\(index + 1)", "F\(index + 1)", 112 + index) }
        return keys
    }()
}
