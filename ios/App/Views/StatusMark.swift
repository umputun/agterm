import agtermCore
import SwiftUI

/// StatusMark is a session's status glyph as its host draws it.
struct StatusMark: View {
    let status: CatalogStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        let shape = status.shape.flatMap(StatusShape.init(rawValue:)) ?? .circle
        let blinks = status.blink == true && !reduceMotion
        Image(systemName: shape.symbolName)
            .font(.system(size: 10, weight: shape.isStroke ? .heavy : .regular))
            .foregroundStyle(Self.color(for: status.state, override: status.color))
            .opacity(dimmed ? 0.2 : 1)
            .animation(blinks ? .easeInOut(duration: 0.5).repeatForever(autoreverses: true) : .default, value: dimmed)
            .onChange(of: blinks, initial: true) { _, on in dimmed = on }
            .accessibilityLabel(status.state.rawValue)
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

    private static let pink = Color(uiColor: UIColor { traits in
        UIColor(agtermHex: traits.userInterfaceStyle == .dark ? TintColor.pinkHex.dark : TintColor.pinkHex.light) ?? .systemPink
    })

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
        case .pink: pink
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
