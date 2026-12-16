import SwiftUI
import UIKit

/// ComposeDraft is compose text bound to the pane it was opened on.
struct ComposeDraft: Identifiable {
    let pane: UUID
    var text = ""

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

/// ComposeSlot is the sheet's draft and, per pane, the drafts a card set aside until compose opens on that pane again.
struct ComposeSlot {
    var open: ComposeDraft?
    private(set) var setAside: [UUID: ComposeDraft] = [:]

    mutating func start(pane: UUID) {
        open = setAside.removeValue(forKey: pane) ?? ComposeDraft(pane: pane)
    }

    mutating func yield() {
        guard let open else { return }
        setAside[open.pane] = open
        self.open = nil
    }

    func saved(for pane: UUID) -> ComposeDraft? {
        guard let draft = setAside[pane], !draft.text.isEmpty else { return nil }
        return draft
    }
}

/// ComposeSheet edits text for the pane with the keyboard's dictation, and Insert pastes it without a Return.
struct ComposeSheet: View {
    @Binding var draft: ComposeDraft
    let pane: PaneSession
    @State private var refusal: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                PlainTextView(text: $draft.text)
                    .accessibilityIdentifier("compose-editor")
                if let reason = blocker ?? refusal {
                    Text(reason).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("compose-reason")
                }
            }
            .padding(.horizontal)
            .safeAreaInset(edge: .bottom) {
                Button(action: insert) {
                    Text("Insert").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(insertDisabled)
                .padding()
                .accessibilityIdentifier("compose-insert-bottom")
            }
            .navigationTitle("Compose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("compose-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert", action: insert)
                        .disabled(insertDisabled)
                        .accessibilityIdentifier("compose-insert")
                }
            }
        }
        .interactiveDismissDisabled(!draft.text.isEmpty)
        .onChange(of: draft.text) { refusal = nil }
    }

    private var insertDisabled: Bool { draft.text.isEmpty || blocker != nil }

    private var blocker: String? {
        draft.blocker(shown: pane.pane.identity, open: pane.inputOpen)
    }

    // the paste mode is the program's and changes without the view hearing of it, so only the paste itself can tell
    private func insert() {
        guard blocker == nil else { return }
        refusal = ComposeDraft.refusal(pane.screen.input.paste(draft.text))
        if refusal == nil { dismiss() }
    }
}

/// PlainTextView takes text as typed, like the terminal's keyboard: TextEditor cannot turn off smart quotes and dashes,
/// which would change what a shell reads.
private struct PlainTextView: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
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
        if view.text != text { view.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ view: UITextView) { text.wrappedValue = view.text }
    }
}
