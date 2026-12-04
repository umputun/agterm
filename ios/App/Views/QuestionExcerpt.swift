import SwiftUI

/// QuestionExcerpt shows the text Claude wrote before its question, clipped to a few lines with "more" when it is
/// longer, so the question below stays in view.
struct QuestionExcerpt: View {
    let text: String
    @State private var expanded = false
    @State private var clipped: CGFloat = 0
    @State private var full: CGFloat = 0

    static let collapsedLines = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Claude said").font(.caption).foregroundStyle(.secondary).textCase(.uppercase)
            Text(Self.rendered(text))
                .lineLimit(expanded ? nil : Self.collapsedLines)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !expanded { clipped = $0 } }
                .background {
                    Text(Self.rendered(text)).fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { full = $0 }
                }
                .textSelection(.enabled)
                .accessibilityIdentifier("question-excerpt")
            if expanded || full > clipped + 1 {
                Button(expanded ? "less" : "more") { expanded.toggle() }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("question-excerpt-more")
            }
        }
    }

    /// rendered reads inline markdown, keeping line breaks, and keeps a link's label without its target: the text can
    /// quote tool output, and a tap would leave the sheet for whatever app the target names.
    static func rendered(_ text: String) -> AttributedString {
        var rendered = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        rendered.link = nil
        return rendered
    }
}
