import UIKit

/// KeyInputView takes the keyboard and hands every key to the input as its own write. It is a real text view, since
/// dictation goes on only while it finds its own words in the text, and it idles on one space, since the keyboard
/// repeats a held Backspace only over text.
@MainActor
final class KeyInputView: UITextView, UITextViewDelegate {
    private static let idle = " "
    var input: TerminalInput? {
        didSet {
            oldValue?.latchChanged = {}
            input?.latchChanged = { [weak self] in
                self?.offerLetters()
                self?.latchChanged()
            }
            offerLetters()
        }
    }
    var latchChanged: () -> Void = {}
    /// waiting gets the words dictation or composing may still change, which the pane does not have yet.
    var waiting: (String) -> Void = { _ in }
    /// cellWidth is how far a space bar drag goes for one arrow key.
    var cellWidth: () -> CGFloat = { 8 }
    // a key asks before it inserts; dictation puts its guesses in without asking
    private var typed = false
    private var composing = false
    // where the last arrow of a space bar drag left the cursor; a full cell back takes a step back, so jitter sends none
    private var dragged: CGFloat?

    init() {
        super.init(frame: .zero, textContainer: nil)
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        if #available(iOS 18.0, *) { writingToolsBehavior = .none }
        scrollsToTop = false
        isAccessibilityElement = false
        delegate = self
        reset()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var words: String {
        // dictation marks the place of its final text with an attachment
        String(text.dropFirst(Self.idle.count).filter { $0 != "\u{FFFC}" })
    }

    private func reset() {
        typed = false
        composing = false
        if text != Self.idle { text = Self.idle }
        selectedRange = NSRange(location: Self.idle.count, length: 0)
        waiting("")
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard markedTextRange == nil else { return true }
        typed = !text.isEmpty
        if !typed, range.length > 0 { input?.key(.backspace) }
        return typed
    }

    // a key stays out of the text: a change there makes the Korean keyboard forget the syllable it is building
    override func insertText(_ text: String) {
        guard typed, markedTextRange == nil else { return super.insertText(text) }
        typed = false
        // to replace that syllable the keyboard first deletes a character here, without asking
        if self.text.isEmpty {
            input?.key(.backspace)
            super.insertText(Self.idle)
        }
        input?.insert(text)
    }

    func textViewDidChange(_ textView: UITextView) {
        if markedTextRange != nil {
            typed = false
            composing = true
        } else if composing {
            let done = words
            reset()
            if !done.isEmpty { input?.insert(done) }
            return
        }
        waiting(Self.oneLine(words))
    }

    // a line break would run the words before it as a command
    private static func oneLine(_ said: String) -> String {
        said.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {
        let said = Self.oneLine(dictationResult.map(\.text).joined())
        reset()
        if !said.isEmpty { input?.insert(said) }
    }

    override func dictationRecognitionFailed() { reset() }

    override func resignFirstResponder() -> Bool {
        defer {
            reset()
            dragged = nil
        }
        return super.resignFirstResponder()
    }

    // sideways only: up and down would recall the shell's history
    override func beginFloatingCursor(at point: CGPoint) { dragged = point.x }

    override func updateFloatingCursor(at point: CGPoint) {
        guard var at = dragged else { return }
        let width = cellWidth()
        while abs(point.x - at) >= width {
            let right = point.x > at
            input?.key(right ? .right : .left)
            at += right ? width : -width
        }
        dragged = at
    }

    override func endFloatingCursor() { dragged = nil }

    override var undoManager: UndoManager? { nil }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool { action == #selector(escaped) }

    // a hardware Escape never arrives as a press while a text input is first responder
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escaped))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func escaped() { input?.key(.escape) }

    // ctrl reaches only ASCII keys, so a latched ctrl swaps in a Latin layout for its one key
    private func offerLetters() {
        let type: UIKeyboardType = input?.ctrlLatched == true ? .asciiCapable : .default
        guard keyboardType != type else { return }
        keyboardType = type
        if isFirstResponder { reloadInputViews() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // the arrows pick among a composed word's candidates
        guard markedTextRange == nil else { return super.pressesBegan(presses, with: event) }
        var rest = presses
        for press in presses {
            guard let pressed = press.key, let key = Self.key(pressed) else { continue }
            rest.remove(press)
            input?.key(key)
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    private static func key(_ key: UIKey) -> PaneKey? {
        switch key.keyCode {
        case .keyboardUpArrow: return .up
        case .keyboardDownArrow: return .down
        case .keyboardRightArrow: return .right
        case .keyboardLeftArrow: return .left
        case .keyboardTab: return key.modifierFlags.contains(.shift) ? .shiftTab : .tab
        default: break
        }
        guard key.modifierFlags.contains(.control), let letter = key.charactersIgnoringModifiers.lowercased().first,
              letter >= "a", letter <= "z" else { return nil }
        return .ctrl(letter)
    }
}
