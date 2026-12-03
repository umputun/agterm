import SwiftUI
import UIKit

/// TerminalView shows a pane's terminal with local scroll and selection, and holds the keyboard while `keyboard` is set.
/// A tap on it calls `showKeyboard`. `grid` is told the grid that fits the laid-out pane. The view ignores the keyboard's safe area, so the keyboard covers
/// the pane instead of resizing it; the host moves the drawing so the cursor row stays above the keyboard.
struct TerminalView: View {
    let screen: TerminalScreen
    let keyboard: Bool
    var showKeyboard: () -> Void = {}
    let grid: (_ cols: Int, _ rows: Int) -> Void

    var body: some View {
        TerminalHostView(screen: screen, keyboard: keyboard, showKeyboard: showKeyboard, grid: grid)
            .ignoresSafeArea(.keyboard)
    }
}

private struct TerminalHostView: UIViewRepresentable {
    let screen: TerminalScreen
    let keyboard: Bool
    let showKeyboard: () -> Void
    let grid: (_ cols: Int, _ rows: Int) -> Void

    func makeUIView(context: Context) -> TerminalHost {
        TerminalHost()
    }

    func updateUIView(_ host: TerminalHost, context: Context) {
        host.attach(screen)
        host.grid = grid
        host.tapped = showKeyboard
        host.canvas.terminal = screen.terminal
        DispatchQueue.main.async {
            if keyboard, !host.keys.isFirstResponder { host.keys.becomeFirstResponder() }
            if !keyboard, host.keys.isFirstResponder { host.keys.resignFirstResponder() }
        }
    }
}

/// TerminalHost lays out the canvas, scrolls it by drag, selects by long press with Copy, asks for the keyboard on a tap,
/// and tracks the keyboard so the canvas knows how much of it stays visible.
@MainActor
final class TerminalHost: UIView, @preconcurrency UIEditMenuInteractionDelegate {
    let canvas = TerminalCanvas()
    let keys = KeyInputView()
    var grid: (Int, Int) -> Void = { _, _ in }
    /// tapped runs on a tap that has no selection to clear.
    var tapped: () -> Void = {}
    private weak var screen: TerminalScreen?
    private var fitted: (cols: Int, rows: Int)?
    private var dragged: CGFloat = 0
    // taken as the menu opens: output arriving while it is up can scroll the selected rows away
    private var copied: String?
    private lazy var menu = UIEditMenuInteraction(delegate: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        addSubview(canvas)
        addSubview(keys)
        addInteraction(menu)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:))))
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(selected(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap)))
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardMoved(_:)), name: UIResponder.keyboardWillChangeFrameNotification,
                                               object: nil)
        accessibilityIdentifier = "pane-terminal"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func attach(_ screen: TerminalScreen) {
        guard self.screen !== screen else { return }
        self.screen = screen
        keys.input = screen.input
        screen.redraw = { [weak self] in self?.canvas.setNeedsDisplay() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        canvas.frame = bounds
        let fit = TerminalGrid.fit(bounds.size, cell: canvas.cell)
        guard bounds.width > 0, bounds.height > 0, fitted.map({ $0 != fit }) ?? true else { return }
        fitted = fit
        grid(fit.cols, fit.rows)
    }

    @objc private func keyboardMoved(_ note: Notification) {
        guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, let screen = window?.screen else { return }
        // the frame is in the screen's coordinates, not the window's
        let overlap = bounds.intersection(convert(end, from: screen.coordinateSpace)).height
        canvas.visibleHeight = overlap > 0 ? bounds.height - overlap : nil
    }

    @objc private func scrolled(_ pan: UIPanGestureRecognizer) {
        guard canvas.selection == nil, let terminal = canvas.terminal else { return }
        if pan.state == .began { dragged = 0 }
        let moved = pan.translation(in: self).y - dragged
        let rows = Int(moved / canvas.cell.height)
        guard rows != 0 else { return }
        dragged += CGFloat(rows) * canvas.cell.height
        terminal.scroll(-rows)
        canvas.setNeedsDisplay()
    }

    @objc private func selected(_ press: UILongPressGestureRecognizer) {
        let point = canvas.point(at: press.location(in: canvas))
        switch press.state {
        case .began:
            canvas.selection = TerminalSelection(anchor: point, end: point)
        case .changed:
            canvas.selection?.end = point
        case .ended:
            menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: press.location(in: self)))
        default:
            break
        }
    }

    @objc func tap() {
        guard canvas.selection == nil else {
            canvas.selection = nil
            return
        }
        tapped()
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let selection = canvas.selection, let terminal = canvas.terminal else { return nil }
        copied = selection.text(in: terminal.frame())
        return UIMenu(children: [UIAction(title: "Copy") { [weak self] _ in self?.copySelection() }])
    }

    func copySelection() {
        guard let copied else { return }
        UIPasteboard.general.string = copied
        self.copied = nil
        canvas.selection = nil
    }
}

/// KeyInputView takes the keyboard and hands every key to the input as its own write.
@MainActor
final class KeyInputView: UIView, UIKeyInput {
    var input: TerminalInput?
    var hasText: Bool { true }
    override var canBecomeFirstResponder: Bool { true }

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable

    // a hardware Escape never arrives as a press while a text input is first responder
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escaped))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func escaped() { input?.key(.escape) }

    func insertText(_ text: String) { input?.insert(text) }

    func deleteBackward() { input?.key(.backspace) }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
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

/// KeyRow is one row of the keys the software keyboard lacks, sized to fit with no scrolling: the keyboard toggle, esc,
/// tab, ^C, the arrow key (drag on it, `ArrowPad`), return, and a menu with shift-tab, ctrl and paste.
struct KeyRow: View {
    let screen: TerminalScreen
    @Binding var keyboard: Bool
    @State private var arrows: ArrowPad?
    @GestureState private var holding = false

    var body: some View {
        HStack(spacing: 6) {
            button("keyboard", system: keyboard ? "keyboard.chevron.compact.down" : "keyboard") { keyboard.toggle() }
            button("esc") { screen.input.key(.escape) }
            button("tab") { screen.input.key(.tab) }
            button("^C") { screen.input.key(.ctrl("c")) }
            arrowKey
            button("return", system: "return") { screen.input.key(.enter) }
            Menu {
                Button("⇧tab") { screen.input.key(.shiftTab) }
                Toggle("ctrl", isOn: Binding(get: { screen.input.ctrlLatched }, set: { screen.input.ctrlLatched = $0 }))
                Button("Paste", systemImage: "doc.on.clipboard") {
                    if let text = UIPasteboard.general.string { screen.input.paste(text) }
                }
            } label: {
                KeyFace(pressed: screen.input.ctrlLatched) { Image(systemName: "ellipsis") }
            }
            .accessibilityLabel("more keys")
            .accessibilityIdentifier("key-more")
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .disabled(!screen.open)
        .onAppear { arrows = arrows ?? ArrowPad(send: { [screen] in screen.input.key($0) }, isOpen: { [screen] in screen.open }) }
        .onDisappear { arrows?.end() }
        .onChange(of: screen.open) { if !screen.open { arrows?.end() } }
        .alert("Not pasted", isPresented: Binding(get: { screen.pasteRefused }, set: { screen.pasteRefused = $0 })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The text has line breaks, and the program here did not ask for a paste, so each line would run as typed.")
        }
    }

    private var arrowKey: some View {
        KeyFace(pressed: arrows?.direction != nil) { Image(systemName: Self.arrowSymbol(arrows?.direction)) }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($holding) { _, held, _ in held = true }
                .onChanged { arrows?.drag($0.translation) }
                .onEnded { _ in arrows?.end() })
            // GestureState resets on cancellation as well as on the end, which onEnded alone misses
            .onChange(of: holding) { if !holding { arrows?.end() } }
            .accessibilityElement()
            .accessibilityLabel("arrows")
            .accessibilityHint("drag toward an arrow")
            .accessibilityAction(named: "up") { screen.input.key(.up) }
            .accessibilityAction(named: "down") { screen.input.key(.down) }
            .accessibilityAction(named: "left") { screen.input.key(.left) }
            .accessibilityAction(named: "right") { screen.input.key(.right) }
            .accessibilityIdentifier("key-arrows")
    }

    static func arrowSymbol(_ direction: PaneKey?) -> String {
        switch direction {
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .left: "arrow.left"
        case .right: "arrow.right"
        default: "arrow.up.and.down.and.arrow.left.and.right"
        }
    }

    private func button(_ title: String, system: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            KeyFace(pressed: false) {
                if let system { Image(systemName: system) } else { Text(title).font(.system(.callout, design: .monospaced)) }
            }
        }
        .buttonStyle(KeyPress())
        .accessibilityLabel(title)
        .accessibilityIdentifier("key-\(title)")
    }
}

/// KeyFace is the look every key in the row shares: an equal share of the row's width, the tint on a filled rounded key.
private struct KeyFace<Content: View>: View {
    let pressed: Bool
    @ViewBuilder let content: Content

    var body: some View {
        content
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 34)
            .foregroundStyle(.tint)
            .background(pressed ? AnyShapeStyle(Color.accentColor.opacity(0.4)) : AnyShapeStyle(.fill.tertiary),
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

/// KeyPress dims a key while it is held.
private struct KeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
    }
}
