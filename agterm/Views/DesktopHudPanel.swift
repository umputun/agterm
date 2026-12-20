import agtermCore
import SwiftUI

/// Keep the measured Core Text face with its session. Embedded fonts cannot be reopened by name.
@MainActor @Observable
final class HudAppearance {
    private static let cache = NSMapTable<Session, HudAppearance>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                                 valueOptions: .strongMemory)
    static func forSession(_ session: Session) -> HudAppearance {
        if let existing = cache.object(forKey: session) { return existing }
        let appearance = HudAppearance()
        cache.setObject(appearance, forKey: session)
        return appearance
    }

    private(set) var font: CTFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private(set) var links = HudLinkClick.Settings()

    func update(font: CTFont) {
        self.font = font
        links = GhosttyApp.shared.hudLinkSettings
    }
}

/// The overlay host owns placement, border and corner clipping. Use its actual bounds after resizing.
struct DesktopHudPanel: View {
    let spec: HudSpec
    let appearance: HudAppearance
    let foreground: Color
    let background: Color
    let visible: Bool
    @State private var hover = LinkHoverModel()

    var body: some View {
        let font = appearance.font
        let cell = ControlServer.cellSize(font: font)
        let inset = ControlServer.windowPadding
        GeometryReader { area in
            let panel = PaneMetrics(cellWidth: cell.width, cellHeight: cell.height,
                                    paneWidth: area.size.width, paneHeight: area.size.height,
                                    paddingWidth: inset.horizontal, paddingHeight: inset.vertical)
            let lines = HudLayout.nativeRows(for: spec, panel: panel)
            HudPanelContent(spec: spec, rows: lines, cell: CGSize(width: cell.width, height: cell.height),
                            foreground: NSColor(agtermHex: spec.textColor).map(Color.init(nsColor:)) ?? foreground,
                            links: visible ? hover : nil, linkSettings: appearance.links)
                .font(Font(font))
                .padding(.horizontal, inset.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(NSColor(agtermHex: spec.backgroundColor).map(Color.init(nsColor:)) ?? background)
        .background {
            if visible { HudLinkMarker(model: hover, target: nil) }
        }
        .allowsHitTesting(false)
        .preference(key: LinkHoverModelKey.self, value: visible ? hover : nil)
        .accessibilityIdentifier("pane-hud")
    }
}
