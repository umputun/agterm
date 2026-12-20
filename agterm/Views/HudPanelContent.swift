import agtermCore
import SwiftUI

/// The host supplies the panel frame and font. Both platforms share text styling, row alignment and animation.
struct HudPanelContent: View {
    let spec: HudSpec
    let rows: [[HudMarkdown.Run]]
    let cell: CGSize
    let foreground: Color
    #if os(macOS)
    let links: LinkHoverModel?
    let linkSettings: HudLinkClick.Settings
    #endif

    var body: some View {
        let gutter = spec.spinner == nil ? 0 : cell.width * CGFloat(HudLayout.spinnerWidth)
        VStack(alignment: spec.markdown || spec.alignLeading ? .leading : .center, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: 0) {
                    if index == 0, let spinner = spec.spinner {
                        spinnerView(spinner)
                            .frame(width: gutter, alignment: .leading)
                            .accessibilityHidden(true)
                    } else if spec.markdown || spec.alignLeading {
                        Color.clear.frame(width: gutter, height: 0)
                    }
                    rowText(row)
                }
                .frame(height: cell.height)
            }
        }
        .lineLimit(1)
        .foregroundStyle(foreground)
        .padding(.horizontal, cell.width * CGFloat(HudLayout.horizontalPadding))
        .frame(maxWidth: .infinity, alignment: spec.alignLeading ? .leading : .center)
    }

    @ViewBuilder private func spinnerView(_ style: HudSpinner) -> some View {
        #if os(macOS)
        // Keep the gutter but stop the timeline for hidden deck sessions.
        if links == nil { Color.clear } else { SpinnerGlyph(style: style) }
        #else
        SpinnerGlyph(style: style)
        #endif
    }

    @ViewBuilder private func rowText(_ row: [HudMarkdown.Run]) -> some View {
        #if os(macOS)
        if let links {
            ForEach(Array(HudLinkClick.segments(row, settings: linkSettings).enumerated()), id: \.offset) { _, segment in
                Text(text(segment.runs, foreground: foreground))
                    .background {
                        if let target = segment.target {
                            HudLinkMarker(model: links, target: target)
                        }
                    }
            }
        } else {
            Text(text(row, foreground: foreground))
        }
        #else
        Text(text(row, foreground: foreground))
        #endif
    }

    private func text(_ row: [HudMarkdown.Run], foreground: Color) -> AttributedString {
        var out = AttributedString()
        for run in row {
            var part = AttributedString(run.text)
            var intent: InlinePresentationIntent = []
            if run.style.contains(.bold) { intent.insert(.stronglyEmphasized) }
            if run.style.contains(.italic) { intent.insert(.emphasized) }
            part.inlinePresentationIntent = intent
            if run.style.contains(.strikethrough) { part.strikethroughStyle = .single }
            if run.style.contains(.underline) { part.underlineStyle = .single }
            if run.style.contains(.dim) { part.foregroundColor = foreground.opacity(0.6) }
            out += part
        }
        return out
    }
}

private struct SpinnerGlyph: View {
    let style: HudSpinner

    var body: some View {
        let interval = style.interval
        TimelineView(.periodic(from: .now, by: interval)) { context in
            let frames = style.frames
            Text(frames[Int(context.date.timeIntervalSinceReferenceDate / interval) % frames.count])
        }
    }
}
