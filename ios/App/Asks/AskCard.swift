import agtermCore
import SwiftUI

/// AskCard is screens 10 to 12: an ask over the dimmed terminal with its form and the caller's buttons, which turn into
/// "Response sent" once one is pressed. Only a button answers; there is no swipe to dismiss.
struct AskCard: View {
    @Bindable var card: PaneAsk
    /// side names the pane in a split session, nil otherwise.
    let side: String?
    let press: (Int) -> Void
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            // as tall as its content and scrolling past what the keyboard leaves, with the buttons kept in view; one
            // view, so a focused field keeps focus
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let side { Text(side).font(.caption).foregroundStyle(.secondary) }
                    Text(card.request.title).font(.headline)
                    if let message = card.request.message, !message.isEmpty {
                        Text(message).font(.subheadline).foregroundStyle(.secondary)
                    }
                    form
                }
                .padding([.horizontal, .top])
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .frame(maxHeight: height > 0 ? height : nil)
            footer.padding([.horizontal, .bottom])
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("ask-card")
    }

    @ViewBuilder private var form: some View {
        if let input = card.request.input {
            Group {
                if input.mode == .multiline {
                    TextEditor(text: $card.draft.text).frame(minHeight: 80, maxHeight: 160)
                } else {
                    TextField(input.placeholder ?? "", text: $card.draft.text)
                }
            }
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(card.sent)
            .accessibilityIdentifier("ask-input")
        }
        if let choices = card.request.choices {
            ForEach(Array(choices.choices.enumerated()), id: \.element.id) { index, choice in
                Button { card.draft.toggle(at: index) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        mark(checked: card.draft.checked.contains(choice.id), multiple: choices.multiple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(choice.label).foregroundStyle(.primary)
                            if let subtitle = choice.subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(card.sent)
                .accessibilityIdentifier("ask-choice-\(choice.id)")
            }
            if let other = choices.other {
                // the mark alone toggles, so a tap that places the caret never unchecks the typed answer
                HStack(spacing: 10) {
                    Button { card.draft.toggle(at: choices.choices.count) } label: {
                        mark(checked: card.draft.otherSelected, multiple: choices.multiple)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ask-other-mark")
                    TextField(other, text: $card.draft.text).textFieldStyle(.roundedBorder).accessibilityIdentifier("ask-other")
                }
                .disabled(card.sent)
            }
        }
    }

    private func mark(checked: Bool, multiple: Bool) -> some View {
        Image(systemName: multiple ? (checked ? "checkmark.square.fill" : "square") : (checked ? "largecircle.fill.circle" : "circle"))
            .foregroundStyle(checked ? Color.accentColor : .secondary)
    }

    @ViewBuilder private var footer: some View {
        if card.sent {
            Text("Response sent").font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("ask-sent")
        } else {
            // up to six caller buttons: one row when they fit, a column otherwise
            ViewThatFits(in: .horizontal) {
                HStack {
                    countdown
                    Spacer()
                    buttons
                }
                VStack(alignment: .trailing, spacing: 8) {
                    countdown.frame(maxWidth: .infinity, alignment: .leading)
                    buttons
                }
            }
        }
    }

    @ViewBuilder private var countdown: some View {
        if let deadline = card.deadline {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("closes in \(Self.countdown(deadline.timeIntervalSince(context.date)))")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    private var buttons: some View {
        ForEach(Array(card.request.buttons.enumerated()), id: \.element.id) { index, button in
            action(button, index)
        }
    }

    @ViewBuilder private func action(_ button: ControlAskButton, _ index: Int) -> some View {
        let label = Button(button.label, role: button.id == card.request.destructiveID ? .destructive : nil) { press(index) }
            .disabled(!card.valid(buttonAt: index))
            .accessibilityIdentifier("ask-button-\(button.id)")
        if button.id == card.request.defaultID {
            label.buttonStyle(.borderedProminent)
        } else {
            label.buttonStyle(.bordered)
        }
    }

    static func countdown(_ seconds: TimeInterval) -> String {
        let left = max(0, Int(seconds.rounded(.up)))
        return String(format: "%d:%02d", left / 60, left % 60)
    }
}
