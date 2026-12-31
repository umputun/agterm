import agtermCore
import SwiftUI

/// SessionPanelBar is the title bar of a session panel: the window title bar's own label over a page strip's height.
struct SessionPanelBar: View {
    let title: TitlebarLabel
    let toolTipsShown: Bool
    let foreground: Color
    let background: Color
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                title
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sessionPanel.title")
                Button(action: onClose) { Image(systemName: "xmark").font(.system(size: 12)) }
                    .buttonStyle(HtmlToolbarButtonStyle(tint: foreground))
                    .toolTip("Close", isShown: toolTipsShown)
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("sessionPanel.close")
            }
            .padding(.horizontal, 10)
            .frame(height: HtmlOverlay.stripHeight)
            Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
        }
        .foregroundStyle(foreground)
        .background(background)
    }
}
