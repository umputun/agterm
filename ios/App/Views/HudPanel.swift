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
        return HudPanelContent(spec: spec, rows: layout.rows, cell: cell, foreground: foreground)
            .font(Font(font))
            .padding(.vertical, CGFloat(HudLayout.verticalPadding(for: spec)) * cell.height)
            .background(background, in: RoundedRectangle(cornerRadius: corner))
            .overlay {
                if spec.frame { RoundedRectangle(cornerRadius: corner).strokeBorder(Color.white.opacity(HudLayout.borderOpacity)) }
            }
    }

    // the host accepts a HUD color with or without its leading #
    private static func hex(_ color: String?) -> String? {
        color.map { $0.hasPrefix("#") ? $0 : "#" + $0 }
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
