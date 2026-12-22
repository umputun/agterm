import agtermCore
import SwiftUI
import UIKit

/// ComposeDraft is compose text bound to the pane it was opened on.
struct ComposeDraft: Identifiable {
    let pane: UUID
    var text = ""
    /// sent is a draft already pasted by Send, kept on screen only until its Return goes out.
    var sent = false

    var id: UUID { pane }

    static let paused = "Typing is paused on this pane."

    func blocker(shown: UUID, open: Bool) -> String? {
        if shown != pane { return "Written for another pane." }
        if !open { return Self.paused }
        return nil
    }

    static func refusal(_ outcome: PasteOutcome) -> String? {
        switch outcome {
        case .sent: nil
        case .closed: paused
        case .refused: PasteOutcome.refusal
        }
    }
}

/// ComposeDrafts is a host's unsent compose text by the pane it was written for. It stays in memory: typed text can hold
/// a secret.
struct ComposeDrafts {
    private var kept: [UUID: (session: UUID, text: String)] = [:]

    // a sent draft goes, so no later Send pastes it again
    mutating func keep(_ draft: ComposeDraft, session: UUID) {
        kept[draft.pane] = draft.sent || draft.text.isEmpty ? nil : (session, draft.text)
    }

    mutating func drop(pane: UUID) { kept[pane] = nil }

    func text(for pane: UUID) -> String? { kept[pane]?.text }

    /// stranded is a pane of `session` that holds text and is gone while `shown` is still there. A held pane is not gone:
    /// it can run again under the same identity.
    func stranded(session: UUID, shown: UUID, panes: [CatalogPane]) -> UUID? {
        let listed = Set(panes.map(\.identity))
        guard listed.contains(shown) else { return nil }
        return kept.first { $1.session == session && !listed.contains($0) }?.key
    }
}

enum ComposeSends {
    static let key = "composeSends"
}

/// ComposeAtBottom is where the compose panel sits, kept for every pane: false at the top, true above the keyboard.
enum ComposeAtBottom {
    static let key = "composeAtBottom"
}

/// ComposePanel edits text for the pane, at the top of the screen or above the keyboard, in the terminal's colors.
struct ComposePanel: View {
    @Binding var draft: ComposeDraft
    let reason: String?
    let action: String
    let disabled: Bool
    let background: Color
    let foreground: Color
    let submit: () -> Void
    let close: () -> Void
    let delete: () -> Void
    let atBottom: Bool
    let travel: CGFloat
    let flip: () -> Void
    @GestureState(resetTransaction: Transaction(animation: .snappy)) private var dragged: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var editorHeight = 112
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // the editor gives way first where the pane is short, a phone on its side with the keyboard up
            PlainTextView(text: $draft.text, locked: draft.sent, color: UIColor(foreground))
                .frame(minHeight: 36, maxHeight: editorHeight)
                .accessibilityIdentifier("compose-editor")
            if let reason {
                Text(reason).font(.system(.footnote, design: .monospaced)).foregroundStyle(foreground.opacity(0.6))
                    .accessibilityIdentifier("compose-reason")
            }
            Rectangle().fill(foreground.opacity(0.3)).frame(height: 1)
            HStack {
                Button("Cancel") { if draft.text.isEmpty { close() } else { asking = true } }
                    .foregroundStyle(foreground.opacity(0.7))
                    .disabled(draft.sent)
                    .accessibilityIdentifier("compose-cancel")
                    .confirmationDialog("Keep this draft?", isPresented: $asking) {
                        Button("Delete Draft", role: .destructive, action: delete)
                        Button("Keep Draft", action: close)
                    }
                grip
                Button(action, action: submit)
                    .bold()
                    .disabled(disabled)
                    .accessibilityIdentifier("compose-send")
            }
            .font(.system(.subheadline, design: .monospaced))
        }
        .padding(10)
        .background(background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(foreground.opacity(0.3)))
        .offset(y: atBottom ? max(-travel, min(0, dragged)) : min(travel, max(0, dragged)))
    }

    // a short drag is a slip; where the panel has little room, half of it is a deliberate move
    private func flipped(by moved: CGFloat) {
        guard travel > 0, (atBottom ? -moved : moved) > min(60, travel / 2) else { return }
        flip()
    }

    // the grip fills the gap between the buttons, so a drag can never press Cancel or Send; global coordinates keep
    // the travel steady while the panel moves under the finger
    private var grip: some View {
        Capsule().fill(foreground.opacity(0.3)).frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 32)
            .contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global)
                .updating($dragged) { value, state, _ in state = value.translation.height }
                .onEnded { flipped(by: $0.translation.height) })
            .accessibilityElement()
            .accessibilityLabel(atBottom ? "Move compose to the top" : "Move compose to the bottom")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { flip() }
            .accessibilityIdentifier("compose-grip")
            .accessibilityHidden(travel <= 0)
    }
}

/// PlainTextView takes text as typed, like the terminal's keyboard: TextEditor cannot turn off smart quotes and dashes,
/// which would change what a shell reads.
private struct PlainTextView: UIViewRepresentable {
    @Binding var text: String
    /// locked refuses edits but keeps the keyboard up, so a Send waiting on its Return does not drop and raise it.
    let locked: Bool
    let color: UIColor

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textColor = color
        view.tintColor = color
        view.backgroundColor = .clear
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.delegate = context.coordinator
        view.text = text
        DispatchQueue.main.async { view.becomeFirstResponder() }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.locked = locked
        view.textColor = color
        view.tintColor = color
        if view.text != text { view.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var locked = false

        init(text: Binding<String>) { self.text = text }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool { !locked }

        func textViewDidChange(_ view: UITextView) { text.wrappedValue = view.text }
    }
}
