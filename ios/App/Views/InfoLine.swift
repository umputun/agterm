import agtermCore
import SwiftUI

/// InfoLine is a session's info line in the list, styled as the Mac sidebar styles it; a source this app cannot parse
/// shows nothing.
struct InfoLine: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let info: PresentationInfo

    // a full-size emoji reads oversized and low, as in the Mac's `SidebarInfoCellView`
    private static let emojiScale: CGFloat = 0.7

    var body: some View {
        if let line = try? SessionInfo.make(source: info.source, markdown: info.markdown, hideAfter: info.hideAfter).get() {
            Text(styled(line.spans)).lineLimit(1)
        }
    }

    private func styled(_ spans: [SessionInfoSpan]) -> AttributedString {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        let emojiSize = caption.pointSize * Self.emojiScale
        return spans.reduce(into: AttributedString()) { line, span in
            for (piece, emoji) in span.emojiRuns {
                var run = AttributedString(piece)
                var font = emoji ? Font.system(size: emojiSize) : .caption
                if span.code { font = font.monospaced() }
                if span.bold { font = font.weight(.semibold) }
                if span.italic { font = font.italic() }
                run.swiftUI.font = font
                run.swiftUI.foregroundColor = Self.color(of: span)
                if emoji { run.swiftUI.baselineOffset = caption.capHeight / 2 - emojiSize * 0.375 }
                line += run
            }
        }
    }

    private static func color(of span: SessionInfoSpan) -> Color {
        guard let tint = span.color.flatMap({ CatalogColor.color($0.rawValue) }) else {
            return Color(uiColor: span.dim ? .tertiaryLabel : .secondaryLabel)
        }
        return tint.opacity(span.dim ? 0.55 : 1)
    }
}
