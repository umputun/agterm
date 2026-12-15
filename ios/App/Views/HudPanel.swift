import agtermCore
import SwiftUI

/// HudPanel draws the host's HUD over the pane with the width and rows the Mac's panel takes in a pane this size;
/// touches pass through to the terminal.
struct HudPanel: View {
    let spec: HudSpec
    let theme: HtmlOverlayTheme
    let fontSize: CGFloat

    var body: some View {
        GeometryReader { area in
            let font = UIFont.monospacedSystemFont(ofSize: CGFloat(spec.fontSize ?? Double(fontSize)), weight: .regular)
            let cell = CGSize(width: ("M" as NSString).size(withAttributes: [.font: font]).width, height: font.lineHeight)
            let layout = HudLayout.nativeLayout(for: spec, pane: PaneMetrics(cellWidth: cell.width, cellHeight: cell.height,
                                                                             paneWidth: area.size.width, paneHeight: area.size.height,
                                                                             paddingWidth: 0, paddingHeight: 0))
            let margin = spec.sticky ? 0 : CGFloat(HudPosition.edgeMarginPercent) / 100
            panel(layout, font: font, cell: cell)
                .frame(width: area.size.width * CGFloat(layout.widthPercent) / 100)
                .padding(.horizontal, spec.position.horizontalBand == .middle ? 0 : area.size.width * margin)
                .padding(.vertical, spec.position.verticalBand == .middle ? 0 : area.size.height * margin)
                .frame(width: area.size.width, height: area.size.height, alignment: alignment)
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("pane-hud")
    }

    private func panel(_ layout: (widthPercent: Int, textColumns: Int, rows: [[HudMarkdown.Run]]), font: UIFont,
                       cell: CGSize) -> some View {
        let background = Color(UIColor(agtermHex: Self.hex(spec.backgroundColor) ?? theme.background) ?? .black)
        let foreground = Color(UIColor(agtermHex: Self.hex(spec.textColor) ?? theme.foreground) ?? .white)
        let corner = spec.frame ? HudLayout.cornerRadius : 0
        let gutter = spec.spinner == nil ? 0 : cell.width * 2
        // as hud.sh lays it out: the glyph leads the first row; plain rows centre one by one, the glyph with its row,
        // while a markdown block centres as a whole at its widest row and later rows keep the glyph's indent
        return VStack(alignment: spec.markdown ? .leading : .center, spacing: 0) {
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: 0) {
                    if index == 0, let spinner = spec.spinner {
                        SpinnerGlyph(style: spinner).frame(width: gutter, alignment: .leading)
                    } else if spec.markdown {
                        Color.clear.frame(width: gutter, height: 0)
                    }
                    Text(text(row, foreground: foreground)).lineLimit(1)
                }
            }
        }
        .frame(width: cell.width * CGFloat(layout.textColumns) + gutter)
        .font(Font(font))
        .foregroundStyle(foreground)
        .padding(.vertical, spec.frame ? cell.height : 0)
        .frame(maxWidth: .infinity)
        .background(background, in: RoundedRectangle(cornerRadius: corner))
        .overlay {
            if spec.frame { RoundedRectangle(cornerRadius: corner).strokeBorder(Color.white.opacity(HudLayout.borderOpacity)) }
        }
    }

    // the host accepts a HUD color with or without its leading #
    private static func hex(_ color: String?) -> String? {
        color.map { $0.hasPrefix("#") ? $0 : "#" + $0 }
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

    private var alignment: Alignment {
        switch (spec.position.verticalBand, spec.position.horizontalBand) {
        case (.leading, .leading): .topLeading
        case (.leading, .middle): .top
        case (.leading, .trailing): .topTrailing
        case (.middle, .leading): .leading
        case (.middle, .middle): .center
        case (.middle, .trailing): .trailing
        case (.trailing, .leading): .bottomLeading
        case (.trailing, .middle): .bottom
        case (.trailing, .trailing): .bottomTrailing
        }
    }
}

private struct SpinnerGlyph: View {
    let style: HudSpinner

    var body: some View {
        let interval = Double(style.interval) ?? 0.1
        TimelineView(.periodic(from: .now, by: interval)) { context in
            let frames = style.frames
            Text(frames[Int(context.date.timeIntervalSinceReferenceDate / interval) % frames.count])
        }
    }
}
