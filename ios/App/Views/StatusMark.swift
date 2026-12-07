import agtermCore
import SwiftUI

/// StatusMark is agterm's status glyph at its default shape and colors; a session's own color overrides the default.
struct StatusMark: View {
    let state: AgentStatus
    var color: String?

    var body: some View {
        Image(systemName: StatusShape.circle.symbolName)
            .font(.system(size: 10))
            .foregroundStyle(Self.color(for: state, override: color))
            .accessibilityLabel(state.rawValue)
    }

    static func color(for state: AgentStatus, override: String?) -> Color {
        if let override, let color = CatalogColor.color(override) { return color }
        switch state {
        case .blocked: return .orange
        case .completed: return .green
        case .active: return CatalogColor.color("#DBD9E6") ?? .blue
        case .idle: return .clear
        }
    }
}

/// CatalogColor reads a catalog tint or status color: one of agterm's tint names, or a hex.
enum CatalogColor {
    static func color(_ text: String) -> Color? {
        switch TintValue(rawValue: text) {
        case .named(let name)?: return named(name)
        case .hex(let hex)?: return Color(hex: hex)
        case nil: return nil
        }
    }

    private static func named(_ name: TintColor) -> Color {
        switch name {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        case .teal: .teal
        case .pink: .pink
        case .brown: .brown
        case .indigo: .indigo
        case .mint: .mint
        }
    }
}

private extension Color {
    /// init takes a `#rrggbb` as `TintValue` normalizes it.
    init?(hex: String) {
        guard hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
