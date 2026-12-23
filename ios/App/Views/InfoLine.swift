import agtermCore
import SwiftUI

/// InfoLine is a session's info line in the list, styled as the Mac sidebar styles it; a source this app cannot parse
/// shows nothing.
struct InfoLine: View {
    let info: PresentationInfo

    var body: some View {
        if let line = try? SessionInfo.make(source: info.source, markdown: info.markdown, hideAfter: info.hideAfter).get() {
            Text(Self.styled(line.spans)).lineLimit(1)
        }
    }

    private static func styled(_ spans: [SessionInfoSpan]) -> AttributedString {
        spans.reduce(into: AttributedString()) { line, span in
            var run = AttributedString(span.text)
            var font = Font.caption
            if span.code { font = font.monospaced() }
            if span.bold { font = font.weight(.semibold) }
            if span.italic { font = font.italic() }
            run.swiftUI.font = font
            run.swiftUI.foregroundColor = color(of: span)
            line += run
        }
    }

    private static func color(of span: SessionInfoSpan) -> Color {
        guard let tint = span.color.flatMap({ CatalogColor.color($0.rawValue) }) else {
            return Color(uiColor: span.dim ? .tertiaryLabel : .secondaryLabel)
        }
        return tint.opacity(span.dim ? 0.55 : 1)
    }
}
