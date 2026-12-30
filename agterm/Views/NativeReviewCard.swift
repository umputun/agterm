import AppKit
import SwiftUI
import agtermCore

/// NativeReviewItem is one card or note as it is drawn. A view is rebuilt and measured only when its item changes.
struct NativeReviewItem: Equatable, Identifiable {
    typealias Key = ReviewModel.Target
    enum Tone {
        case question, remark, change, note

        init(_ kind: ReviewCard.Kind) {
            self = switch kind {
            case .question: .question
            case .remark: .remark
            case .change: .change
            }
        }
    }

    let id: Key
    let tone: Tone
    /// place names what the item is about when where it sits does not: several lines, a line not shown.
    let place: String?
    var card: ReviewCard?
    var reply = ReviewReply()
    /// editing is the text in the open editor, nil while it is closed.
    var editing: String?
    /// isNew is an open editor with no text from before to delete.
    var isNew = true
    var isCurrent = false
    /// choice is the choice the keys act on.
    var choice: Int?
    /// isMissing marks a question that held back a submit.
    var isMissing = false
    let theme: NativeTextTheme
    /// prose is a rendered markdown page, whose text is larger than the terminal's.
    let prose: Bool

    /// size is the text's: a question's is the page's own, anything else stands back a little.
    var size: Double { (prose ? 14 : 13) - (tone == .question || tone == .note ? 0 : 1) }
    var font: NSFont { theme.mono(size) }
}

/// NativeReviewItemView draws a card with its choices and reply, or the user's own note, with the editor while it is open.
struct NativeReviewItemView: View {
    let item: NativeReviewItem
    let review: NativeReview
    @State private var hovered = false
    @State private var hoveredChoice: Int?

    private static let space = "review.item"

    private var scale: CGFloat { item.theme.scale }
    private var font: Font { Font(item.font) }
    private var smallFont: Font { Font(item.theme.mono(12)) }
    private var foreground: Color { Color(nsColor: item.theme.textColor) }
    private var muted: Color { Color(nsColor: item.theme.mutedColor) }
    private var page: Color { Color(nsColor: item.theme.backgroundColor) }
    private var tone: Color { Color(nsColor: item.theme.color(of: item.tone)) }

    var body: some View {
        content
            .coordinateSpace(.named(Self.space))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("review.item")
    }

    @ViewBuilder private var content: some View {
        if let card = item.card {
            box(card)
        } else if let text = item.editing {
            editor(text)
        } else {
            note.background(tone.opacity(hovered || item.isCurrent ? 0.2 : 0.11)).background(page)
                .clipShape(RoundedRectangle(cornerRadius: 4 * scale))
                .overlay { if item.isCurrent { RoundedRectangle(cornerRadius: 4 * scale).strokeBorder(tone.opacity(0.6), lineWidth: 1) } }
                .onHover { hovered = $0 }
        }
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 2 * scale) {
            if let place = item.place { Text(place).font(smallFont).foregroundStyle(muted) }
            Text(verbatim: item.reply.text).font(font).foregroundStyle(foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 6 * scale, leading: 12 * scale, bottom: 8 * scale, trailing: 12 * scale))
        .allowsHitTesting(false)
        .background { writeButton("Edit note") }
    }

    private func writeButton(_ label: String) -> some View {
        Button { review.takeKeys(); review.write(item.id) } label: { Color.clear.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .focusable(false)
            .pointer(.pointingHand)
            .accessibilityLabel(label)
    }

    private func box(_ card: ReviewCard) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let place = item.place {
                Text(place).font(smallFont).foregroundStyle(muted).padding(.bottom, 2 * scale).allowsHitTesting(false)
            }
            NativeReviewText(text: review.text(of: card, font: item.font), onLink: { review.open($0) }, onClick: { review.write(item.id) },
                             onKey: { review.pass($0) }, onFocus: { review.selectPane() }, onPress: { review.pressed() })
            if !card.options.isEmpty { choices(card).padding(.top, 5 * scale) }
            if let text = item.editing {
                editor(text).padding(.top, 8 * scale)
            } else if !item.reply.text.isEmpty {
                note.background(foreground.opacity(0.07))
                    .overlay(alignment: .leading) { Color(nsColor: item.theme.color(of: .note)).frame(width: 3 * scale) }
                    .clipShape(UnevenRoundedRectangle(bottomTrailingRadius: 4 * scale, topTrailingRadius: 4 * scale))
                    .padding(.top, 8 * scale)
            }
        }
        .padding(.vertical, 8 * scale)
        .padding(.leading, 15 * scale)
        .padding(.trailing, 12 * scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { writeButton("Answer") }
        .background(tone.opacity(item.isCurrent ? 0.2 : hovered ? 0.15 : 0.09))
        .background(page)
        .overlay(alignment: .leading) { tone.frame(width: (item.isCurrent ? 6 : 3) * scale) }
        .clipShape(RoundedRectangle(cornerRadius: 4 * scale))
        .overlay { if item.isMissing { RoundedRectangle(cornerRadius: 4 * scale).strokeBorder(tone, lineWidth: 2) } }
        .onHover { hovered = $0 }
    }

    // MARK: Choices

    private func choices(_ card: ReviewCard) -> some View {
        VStack(alignment: .leading, spacing: 2 * scale) {
            ForEach(card.options.indices, id: \.self) { index in
                let option = card.options[index]
                choice(index, card, checked: item.reply.picks.contains(option.label), text: review.text(of: option, item)) {
                    ForEach(review.pictures(in: option), id: \.self) { Image(nsImage: $0).resizable().scaledToFit().frame(maxWidth: $0.size.width) }
                }
            }
            if card.multi {
                choice(card.options.count, card, checked: item.reply.none,
                       text: NSAttributedString(string: "none of these", attributes: [.font: item.theme.mono(item.size - 1),
                                                                                       .foregroundColor: item.theme.mutedColor])) {}
                selectAll(card)
            }
        }
    }

    private func selectAll(_ card: ReviewCard) -> some View {
        let index = card.options.count + 1
        return Button { review.takeKeys(); review.choose(index, of: card) } label: {
            Text(item.reply.picks.count == card.options.count ? "unselect all" : "select all")
                .font(smallFont)
                .foregroundStyle(Color(nsColor: item.theme.linkColor))
                .underline(hoveredChoice == index)
                .padding(.horizontal, 6 * scale)
                .background(highlight(index))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .padding(.leading, -6 * scale)
        .onHover { hover(index, $0) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { review.choices[card.id, default: [:]][index] = $0 }
    }

    private func hover(_ index: Int, _ inside: Bool) {
        if inside { hoveredChoice = index } else if hoveredChoice == index { hoveredChoice = nil }
    }

    private func highlight(_ index: Int) -> some View {
        RoundedRectangle(cornerRadius: 3 * scale)
            .fill(tone.opacity(item.choice == index ? 0.28 : hoveredChoice == index && index <= (item.card?.options.count ?? 0) ? 0.16 : 0))
    }

    private func choice(_ index: Int, _ card: ReviewCard, checked: Bool, text: NSAttributedString,
                        @ViewBuilder pictures: () -> some View) -> some View {
        let ascent = item.font.ascender
        return HStack(alignment: .firstTextBaseline, spacing: 8 * scale) {
            AskChoiceMarker(multiple: card.multi, checked: checked, checkedColor: tone, color: foreground.opacity(0.5))
                .font(.system(size: item.size * scale))
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 4 * scale) {
                NativeReviewText(text: text, onLink: { review.open($0) }, onClick: { review.choose(index, of: card) },
                                 onKey: { review.pass($0) }, onFocus: { review.selectPane() }, onPress: { review.pressed() })
                    .alignmentGuide(.firstTextBaseline) { _ in ascent }
                pictures()
            }
        }
        .padding(.horizontal, 6 * scale)
        .padding(.vertical, 1 * scale)
        .background {
            Button { review.takeKeys(); review.choose(index, of: card) } label: { highlight(index).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .focusable(false)
                .pointer(.pointingHand)
                .accessibilityLabel(text.string)
                .accessibilityValue(checked ? "checked" : "")
                .accessibilityIdentifier("review.choice")
        }
        .padding(.horizontal, -6 * scale)
        .onHover { hover(index, $0) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { review.choices[card.id, default: [:]][index] = $0 }
    }

    // MARK: Editor

    private func editor(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            if let box = review.editorBox {
                AskTextEditor(mode: .multiline, text: text, placeholder: nil, placeholderColor: .clear, style: .terminal, font: item.font,
                              foreground: item.theme.textColor, box: box, onText: { review.typed($0) }, onKey: { review.editorKey($0) },
                              submitModifiers: NativeReview.submitModifiers, onFocus: { review.selectPane() }, onPress: { review.pressed() })
                    .id(ObjectIdentifier(box))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty { Text(hint).font(font).foregroundStyle(muted).padding(.leading, 5).allowsHitTesting(false) }
                    }
                    .padding(.vertical, 8 * scale)
                    .padding(.horizontal, 6 * scale)
                    .background(page, in: RoundedRectangle(cornerRadius: 3 * scale))
                    .overlay { RoundedRectangle(cornerRadius: 3 * scale).strokeBorder(Color(nsColor: item.theme.ruleColor), lineWidth: 1) }
            }
            HStack(spacing: 6 * scale) {
                button("Save", .primary) { review.save() }
                button("Cancel", .plain) { review.model.cancelEditor() }
                if !item.isNew { button("Delete", .danger) { review.model.deleteText() } }
                Spacer()
                Text("⌘↵ save · esc cancel").font(smallFont).foregroundStyle(muted).lineLimit(1)
            }
        }
        .padding(10 * scale)
        .background { Color.clear.contentShape(Rectangle()).pointer(.arrow) }
        .background(foreground.opacity(0.05), in: RoundedRectangle(cornerRadius: 10 * scale))
        .background(page, in: RoundedRectangle(cornerRadius: 10 * scale))
        .overlay {
            RoundedRectangle(cornerRadius: 10 * scale)
                .strokeBorder(item.card == nil ? Color(nsColor: item.theme.accentColor) : tone, lineWidth: 1)
        }
    }

    private func button(_ title: String, _ role: NativeReviewButtonStyle.Role, action: @escaping () -> Void) -> some View {
        Button(title) { review.takeKeys(); action() }
            .buttonStyle(NativeReviewButtonStyle(role: role, theme: item.theme))
            .focusable(false)
    }

    private var hint: String {
        guard let card = item.card else {
            guard case .note(let anchor) = item.id, anchor.lines == nil else { return "note for \(item.place ?? "this line")" }
            return "note for the whole file"
        }
        return card.kind == .question ? "your answer" : "reply"
    }
}

/// NativeReviewButtonStyle draws an editor's buttons: the main one filled, the others outlined.
struct NativeReviewButtonStyle: ButtonStyle {
    enum Role { case primary, plain, danger }

    let role: Role
    let theme: NativeTextTheme

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, role: role, theme: theme) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let role: Role
        let theme: NativeTextTheme
        @State private var hovered = false

        var body: some View {
            let scale = theme.scale, shape = RoundedRectangle(cornerRadius: 4 * scale), foreground = Color(nsColor: theme.textColor)
            let color: Color = switch role {
            case .primary: Color(nsColor: theme.onAccentColor)
            case .plain: foreground
            case .danger: Color(nsColor: theme.color(of: .question))
            }
            configuration.label
                .font(Font(theme.mono(13)))
                .foregroundStyle(color)
                .padding(.horizontal, 10 * scale)
                .frame(height: 25 * scale)
                .background { if role == .primary { shape.fill(Color(nsColor: theme.accentColor)) } }
                .background { shape.fill(foreground.opacity(configuration.isPressed ? 0.2 : hovered ? 0.08 : 0)) }
                .overlay { if role != .primary { shape.strokeBorder(Color(nsColor: theme.ruleColor), lineWidth: 1) } }
                .opacity(role == .primary && (hovered || configuration.isPressed) ? 0.88 : 1)
                .contentShape(Rectangle())
                .pointer(.pointingHand)
                .onHover { hovered = $0 }
        }
    }
}

extension NativeTextTheme {
    func color(of tone: NativeReviewItem.Tone) -> NSColor {
        switch tone {
        case .question: color(.indexed(1)) ?? textColor
        case .remark: linkColor
        case .change: doneColor
        case .note: color(.indexed(3)) ?? textColor
        }
    }

    @MainActor var onAccentColor: NSColor { GhosttyApp.contrastingText(for: accentColor) }
}
