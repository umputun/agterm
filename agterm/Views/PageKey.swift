import AppKit
import WebKit
import agtermCore

/// PageKey offers a shortcut agterm holds back to a page opened with `--page-keys-first`. WebKit reports a real press as
/// used when it only moved the selection, so the page gets a script-made `keydown` and the press itself never reaches it.
@MainActor
enum PageKey {
    static let world = WKContentWorld.world(name: "agterm-keys")

    /// compositionScript keeps the field an input method is composing in, which the web view cannot tell.
    /// It starts as an own property, or a page element of that name would be read instead.
    static let compositionScript = """
        globalThis.agtermComposing = null;
        addEventListener('compositionstart', e => { if (e.isTrusted) globalThis.agtermComposing = e.composedPath()[0]; }, true);
        addEventListener('compositionend', e => { if (e.isTrusted) globalThis.agtermComposing = null; }, true);
        """

    // a frame of another origin hides its document: its press counts as unused, never as its parent's key;
    // through the prototypes: an element named like a property shadows it on its document or form
    private static let script = """
        const get = (proto, name, of) => Object.getOwnPropertyDescriptor(proto, name).get.call(of);
        let doc = document, at = get(Document.prototype, 'activeElement', doc);
        while (at) {
          const root = get(Element.prototype, 'shadowRoot', at);
          const inner = root && get(ShadowRoot.prototype, 'activeElement', root);
          if (inner) {
            at = inner;
            continue;
          }
          const name = get(Element.prototype, 'localName', at);
          if (name !== 'iframe' && name !== 'frame') break;
          doc = get((name === 'iframe' ? HTMLIFrameElement : HTMLFrameElement).prototype, 'contentDocument', at);
          if (!doc) return false;
          at = get(Document.prototype, 'activeElement', doc);
        }
        const view = get(Document.prototype, 'defaultView', doc);
        const isComposing = !!at && view.agtermComposing === at;
        const event = new view.KeyboardEvent('keydown', {...init, view, isComposing, bubbles: true, cancelable: true, composed: true});
        return !EventTarget.prototype.dispatchEvent.call(at ?? doc, event);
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
        let legacy = special?.legacy ?? legacyCode(event.keyCode, typing: event.menuChord?.key ?? "")
        return [
            "key": special?.key ?? typed, "code": special?.code ?? code(of: event.keyCode), "keyCode": legacy, "which": legacy,
            "location": mods.contains(.numericPad) && special?.code.hasPrefix("Arrow") != true ? 3 : 0, "repeat": event.isARepeat,
            "metaKey": mods.contains(.command), "ctrlKey": mods.contains(.control),
            "altKey": mods.contains(.option), "shiftKey": mods.contains(.shift),
        ]
    }

    private static func code(of keyCode: UInt16) -> String {
        if let key = keypad[keyCode] { return "Numpad" + key.name }
        guard let key = latinKey(forKeyCode: keyCode), let scalar = key.unicodeScalars.first else { return "" }
        if let symbol = symbols[key] { return symbol.code }
        return (scalar.properties.isAlphabetic ? "Key" : "Digit") + key.uppercased()
    }

    /// legacyCode is the event's `keyCode`, which hotkey libraries still read. As WebKit's own does, it follows the
    /// character on the active layout; one with no code of its own takes the code of its key's US character.
    static func legacyCode(_ keyCode: UInt16, typing base: String) -> Int {
        if let key = keypad[keyCode] { return key.legacy }
        for character in [base, latinKey(forKeyCode: keyCode) ?? ""] {
            if let legacy = symbols[character]?.legacy ?? shifted[character] { return legacy }
            guard character.utf8.count == 1, let ascii = character.uppercased().utf8.first else { continue }
            if (48...57).contains(ascii) || (65...90).contains(ascii) { return Int(ascii) }
        }
        return 0
    }

    private static let symbols: [String: (code: String, legacy: Int)] = [
        "=": ("Equal", 187), "-": ("Minus", 189), "[": ("BracketLeft", 219), "]": ("BracketRight", 221),
        "'": ("Quote", 222), ";": ("Semicolon", 186), "\\": ("Backslash", 220), ",": ("Comma", 188),
        "/": ("Slash", 191), ".": ("Period", 190), "`": ("Backquote", 192),
    ]

    private static let shifted: [String: Int] = [
        ")": 48, "!": 49, "@": 50, "#": 51, "$": 52, "%": 53, "^": 54, "&": 55, "*": 56, "(": 57, "+": 187, "_": 189,
        "{": 219, "}": 221, "\"": 222, ":": 186, "|": 220, "<": 188, ">": 190, "?": 191, "~": 192,
    ]

    private static let keypad: [UInt16: (name: String, legacy: Int)] = [
        65: ("Decimal", 110), 67: ("Multiply", 106), 69: ("Add", 107), 75: ("Divide", 111), 78: ("Subtract", 109), 81: ("Equal", 187),
        82: ("0", 96), 83: ("1", 97), 84: ("2", 98), 85: ("3", 99), 86: ("4", 100), 87: ("5", 101), 88: ("6", 102), 89: ("7", 103),
        91: ("8", 104), 92: ("9", 105),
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
