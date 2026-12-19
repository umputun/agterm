import agtermCore
import SwiftUI

/// The overlay host owns placement, border and corner clipping. Use its actual bounds after resizing.
struct DesktopHudPanel: View {
    let spec: HudSpec
    let fontFamily: String?
    let fontSize: Double
    let foreground: Color
    let background: Color
    let visible: Bool
    @State private var hover = LinkHoverModel()

    var body: some View {
        let font = ControlServer.hudFont(family: fontFamily, size: fontSize)
        let cell = ControlServer.cellSize(family: fontFamily, size: fontSize)
        let inset = ControlServer.windowPadding
        GeometryReader { area in
            let columns = max(1, Int((area.size.width - 2 * inset.horizontal) / cell.width))
            let rows = max(1, Int((area.size.height - 2 * inset.vertical) / cell.height + 0.001))
            let lines = HudLayout.nativeRows(for: spec, columns: HudLayout.textColumns(in: columns, for: spec), rows: rows)
            HudPanelContent(spec: spec, rows: lines, cell: CGSize(width: cell.width, height: cell.height),
                            foreground: NSColor(agtermHex: spec.textColor).map(Color.init(nsColor:)) ?? foreground,
                            links: visible ? hover : nil)
                .font(Font(font))
                .padding(.horizontal, inset.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NSColor(agtermHex: spec.backgroundColor).map(Color.init(nsColor:)) ?? background)
        .allowsHitTesting(false)
        .preference(key: LinkHoverModelKey.self, value: visible ? hover : nil)
        .accessibilityIdentifier("pane-hud")
    }
}
