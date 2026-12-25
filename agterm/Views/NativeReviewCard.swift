import AppKit
import SwiftUI
import agtermCore

/// NativeReviewItem is one card or note as it is drawn. A view is rebuilt and measured only when its item changes.
struct NativeReviewItem: Equatable, Identifiable {
    enum Key: Hashable { case card(String), note(ReviewAnchor) }
    enum Tone { case question, remark, change, note }

    let id: Key
    let tone: Tone
    /// place names what the item is about when where it sits does not: the whole file, several lines, a line not shown.
    let place: String?
    var card: ReviewCard?
    var reply = ReviewReply()
    /// editing is the text in the open editor, nil while it is closed.
    var editing: String?
    /// saved is whether there is a text to delete.
    var saved = false
    var isCurrent = false
    /// choice is the choice the keys act on.
    var choice: Int?
    /// isMissing marks a question that held back a submit.
    var isMissing = false
    let theme: NativeTextTheme
    /// prose sets the text in the system font, as rendered markdown has it, instead of the terminal's.
    let prose: Bool
}

/// NativeReviewItemView draws a card with its choices and reply, or the user's own note, with the editor while it is open.
struct NativeReviewItemView: View {
    let item: NativeReviewItem
    let review: NativeReview

    private static let space = "review.item"

    private var size: CGFloat { 13 * item.theme.scale }
    private var font: NSFont { item.prose ? .systemFont(ofSize: 14 * item.theme.scale) : item.theme.font }
    private var smallFont: NSFont { item.prose ? .systemFont(ofSize: 11 * item.theme.scale) : item.theme.mono(11) }
    private var foreground: Color { Color(nsColor: item.theme.textColor) }
    private var tone: Color { Color(nsColor: item.theme.color(of: item.tone)) }

    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.4) {
            if let place = item.place {
                Text(place).font(Font(smallFont)).foregroundStyle(foreground.opacity(0.55)).allowsHitTesting(false)
            }
            if let card = item.card {
                NativeReviewText(text: review.text(of: card), onLink: { review.follow($0, in: card) }, onClick: { review.write(item.id) },
                                 onKey: { review.pass($0) })
                if !card.options.isEmpty { choices(card) }
            }
            if let text = item.editing {
                editor(text)
            } else if !item.reply.text.isEmpty {
                written.allowsHitTesting(false)
            }
        }
        .padding(.vertical, size * 0.6)
        .padding(.horizontal, size)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Button { review.write(item.id) } label: { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityLabel(item.card == nil ? "Edit note" : "Answer")
        }
        .background(tone.opacity(item.isCurrent ? 0.2 : 0.1))
        .background(Color(nsColor: item.theme.backgroundColor))
        .overlay(alignment: .leading) { Rectangle().fill(tone).frame(width: item.isCurrent ? 6 : 3) }
        .overlay { if item.isMissing { Rectangle().strokeBorder(tone, lineWidth: 1) } }
        .coordinateSpace(.named(Self.space))
        .environment(\.openURL, OpenURLAction { url in
            review.open(url)
            return .handled
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review.item")
    }

    // the user's own words: the whole of a note, a block of its own under a card
    @ViewBuilder private var written: some View {
        let text = Text(verbatim: item.reply.text).font(Font(font)).foregroundStyle(foreground)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if item.card == nil {
            text
        } else {
            text.padding(.vertical, 4).padding(.horizontal, 10)
                .background(foreground.opacity(0.07))
                .overlay(alignment: .leading) { Rectangle().fill(tone).frame(width: 2) }
        }
    }

    // MARK: Choices

    private func choices(_ card: ReviewCard) -> some View {
        VStack(alignment: .leading, spacing: size * 0.3) {
            ForEach(card.options.indices, id: \.self) { index in
                let option = card.options[index]
                choice(index, card, checked: item.reply.picks.contains(option.label)) {
                    label(option)
                    ForEach(review.pictures(in: option), id: \.self) { Image(nsImage: $0).resizable().scaledToFit().frame(maxWidth: $0.size.width) }
                }
            }
            if card.multi {
                choice(card.options.count, card, checked: item.reply.none) { Text("none of these").foregroundStyle(foreground.opacity(0.55)) }
                let all = item.reply.picks.count == card.options.count
                Button(all ? "Unselect all" : "Select all") { review.choose(card.options.count + 1, of: card) }
                    .buttonStyle(HtmlToolbarButtonStyle(tint: foreground.opacity(0.7), width: nil))
                    .focusable(false)
                    .background(highlight(card.options.count + 1))
            }
        }
        .font(Font(font))
    }

    private func highlight(_ index: Int) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(item.choice == index ? tone.opacity(0.28) : .clear)
    }

    private func choice(_ index: Int, _ card: ReviewCard, checked: Bool, @ViewBuilder label: () -> some View) -> some View {
        Button { review.choose(index, of: card) } label: {
            HStack(alignment: .firstTextBaseline, spacing: size * 0.6) {
                AskChoiceMarker(multiple: card.multi, checked: checked, checkedColor: tone, color: foreground.opacity(0.5))
                    .font(.system(size: size))
                VStack(alignment: .leading, spacing: 4, content: label)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(highlight(index))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .padding(.horizontal, -4)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { review.choices[card.id, default: [:]][index] = $0 }
        .accessibilityValue(checked ? "checked" : "")
        .accessibilityIdentifier("review.choice")
    }

    private func label(_ option: ReviewCard.Option) -> some View {
        var text = review.inline(option.label)
        if option.recommended {
            var mark = AttributedString("  recommended")
            mark.font = Font(smallFont)
            mark.foregroundColor = tone.opacity(0.9)
            text += mark
        }
        if !option.description.isEmpty {
            var description = AttributedString("  ") + review.inline(option.description)
            description.foregroundColor = foreground.opacity(0.55)
            text += description
        }
        return Text(text).foregroundStyle(foreground).tint(Color(nsColor: item.theme.linkColor)).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Editor

    private func editor(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let box = review.editorBox {
                AskTextEditor(mode: .multiline, text: text, placeholder: nil, placeholderColor: .clear, style: .terminal, font: font,
                              foreground: item.theme.textColor, box: box, onText: { review.typed($0) }, onKey: { review.editorKey($0) })
                    .id(ObjectIdentifier(box))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(hint).font(Font(font)).foregroundStyle(foreground.opacity(0.4)).padding(.leading, 5).allowsHitTesting(false)
                        }
                    }
                    .padding(6)
                    .background(Color(nsColor: item.theme.backgroundColor))
                    .overlay { Rectangle().strokeBorder(tone.opacity(0.7), lineWidth: 1) }
            }
            HStack(spacing: 6) {
                Button("Save") { review.save() }
                Button("Cancel") { review.cancelEditor() }
                if item.saved { Button("Delete") { review.deleteText() } }
                Spacer()
                Text("⌘↵ save   esc cancel").font(Font(smallFont)).foregroundStyle(foreground.opacity(0.5))
            }
            .font(.system(size: 12 * item.theme.scale))
            .buttonStyle(HtmlToolbarButtonStyle(tint: foreground, width: nil))
            .focusable(false)
        }
    }

    private var hint: String {
        guard let card = item.card else { return item.place == nil ? "note for this line" : "note for \(item.place ?? "")" }
        return card.kind == .question ? "your answer" : "reply"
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
}

/// NativeReviewText is a card's rendered text: it selects and copies like the page's own, a click on a link follows it
/// and any other click goes to the card.
struct NativeReviewText: NSViewRepresentable {
    let text: NSAttributedString
    let onLink: (Int) -> Void
    let onClick: () -> Void
    let onKey: (NSEvent) -> Void

    func makeNSView(context _: Context) -> NativeReviewTextView { NativeReviewTextView() }

    func updateNSView(_ view: NativeReviewTextView, context _: Context) {
        view.onLink = onLink
        view.onClick = onClick
        view.onKey = onKey
        view.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeReviewTextView, context _: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.height(at: width))
    }
}

/// NativeReviewTextView hands every key to the page, so a click into a card's text leaves the page's keys working.
final class NativeReviewTextView: NSTextView {
    var onLink: ((Int) -> Void)?
    var onClick: (() -> Void)?
    var onKey: ((NSEvent) -> Void)?

    init() {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        layout.usesFontLeading = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: NSAttributedString) {
        guard let textStorage, !textStorage.isEqual(to: text) else { return }
        textStorage.setAttributedString(text)
    }

    func height(at width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height)
    }

    override func mouseDown(with event: NSEvent) {
        let link = event.clickCount == 1 ? link(at: event.locationInWindow) : nil
        super.mouseDown(with: event)
        guard selectedRange().length == 0 else {
            if GhosttyApp.shared.copiesSelection { copy(nil) }
            return
        }
        if let link { onLink?(link) } else if event.clickCount == 1 { onClick?() }
    }

    private func link(at point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let local = convert(point, from: nil)
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(local) else { return nil }
        return textStorage.attribute(.markdownLink, at: layoutManager.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? Int
    }

    override func keyDown(with event: NSEvent) { onKey?(event) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, NativeReview.isSubmit(event) else { return super.performKeyEquivalent(with: event) }
        onKey?(event)
        return true
    }

    // the page takes drops for everything on it
    override func updateDragTypeRegistration() { unregisterDraggedTypes() }
}
