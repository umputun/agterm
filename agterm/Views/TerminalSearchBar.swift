import SwiftUI

/// A compact search bar over the focused terminal pane: magnifier glyph, query field, "N of M" counter,
/// previous/next chevrons, close button. Decoupled from `Session` — the caller binds the needle and passes
/// the display string plus the three callbacks — so it hosts at `detailPane` level, like the floating overlay.
struct TerminalSearchBar: View {
    @Binding var needle: String
    let displayText: String
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onClose: () -> Void

    /// The terminal theme's foreground color for the chrome text + glyphs, so the bar tracks the theme.
    let chromeText: Color
    /// The terminal background color, used as the bar's opaque backing so it reads as a distinct panel.
    let terminalColor: Color
    /// False while a window modal covers the bar, whose AppKit tooltips would otherwise show through it.
    var toolTipsShown = true
    /// takesFocus puts the keyboard in the field when the bar appears. It is false while an open palette holds this
    /// window's keys, and on a text page, whose bar waits for `focusRequest`.
    var takesFocus = true
    /// focusRequest focuses the field and selects its text each time it changes.
    var focusRequest = 0
    /// closesOnCommandPeriod lets ⌘. close the bar as Esc does, as a text page's Find takes it.
    var closesOnCommandPeriod = false
    /// onFocus hears the field take the keyboard, so a page in a split pane can select its pane.
    var onFocus: (() -> Void)?

    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(chromeText.opacity(0.7))
            TextField("Find", text: $needle)
                .textFieldStyle(.plain)
                .foregroundStyle(chromeText)
                // fixed compact width, so the bar stays a narrow right-aligned panel, not a full-width strip
                .frame(width: 120)
                .focused($fieldFocused)
                .onSubmit { onNext() }
                // Shift+Return steps to the previous match; a plain Return falls through to onSubmit (next).
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    onPrevious()
                    return .handled
                }
                .onKeyPress(.escape) { onClose(); return .handled }
                .onExitCommand(perform: closesOnCommandPeriod ? onClose : nil)
                .accessibilityIdentifier("search-field")
            Text(displayText)
                .font(.caption)
                .foregroundStyle(chromeText.opacity(0.7))
                .lineLimit(1)
                // a fixed slot, so the bar keeps its width as the count appears and changes
                .frame(width: 76, alignment: .trailing)
                .accessibilityIdentifier("search-counter")
            chevron(systemName: "chevron.up", help: "Previous match", action: onPrevious)
            chevron(systemName: "chevron.down", help: "Next match", action: onNext)
            chevron(systemName: "xmark", help: "Close search", action: onClose)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(terminalColor, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chromeText.opacity(0.18), lineWidth: 1))
        .shadow(radius: 8)
        .onAppear { if takesFocus { fieldFocused = true } }
        .onChange(of: focusRequest) {
            guard !GhosttySurfaceView.paletteOwnsFocus(in: NSApp.keyWindow) else { return }
            fieldFocused = true
            // the field editor exists only once focus lands, so the select-all waits a turn
            DispatchQueue.main.async {
                guard fieldFocused, let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                editor.selectAll(nil)
            }
        }
        .onChange(of: fieldFocused) { if fieldFocused { onFocus?() } }
    }

    /// A borderless chrome-tinted glyph button (the up/down/close controls), styled to the theme.
    private func chevron(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .foregroundStyle(chromeText.opacity(0.8))
        }
        .buttonStyle(.plain)
        .pointer(.pointingHand)
        .toolTip(help, isShown: toolTipsShown)
        .accessibilityLabel(help)
    }
}
