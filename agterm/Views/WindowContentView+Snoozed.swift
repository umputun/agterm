import agtermCore
import SwiftUI

extension WindowContentView {
    var snoozedButton: some View {
        let empty = library.snoozedAcrossWindows.isEmpty
        let enabled = !empty && !pick.modalPending
        return Button {
            guard !pick.modalPending else { return }
            snoozedPopoverShown.toggle()
        } label: {
            Label("Snoozed sessions", systemImage: InterfaceElement.snoozed.symbolName!)
        }
        .foregroundStyle(chromeText)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .toolTip(helpHint(empty ? "No snoozed sessions" : "Show snoozed sessions", .goToSnoozed), isShown: titlebarTipsShown)
        .accessibilityIdentifier("snoozed-button")
        .popover(isPresented: $snoozedPopoverShown, arrowEdge: .bottom) {
            snoozedPopover
        }
        .onChange(of: empty) { _, isEmpty in
            if isEmpty { snoozedPopoverShown = false }
        }
    }

    private var snoozedPopover: some View {
        let metrics = GhosttyApp.shared.interfaceMetrics
        return ScrollView {
            VStack(spacing: 2) {
                ForEach(library.snoozedAcrossWindows) { entry in
                    snoozedRow(entry)
                }
            }
            .background(
                GeometryReader { rows in
                    Color.clear.preference(key: RowsHeightKey.self, value: rows.size.height)
                }
            )
        }
        .frame(height: metrics.measuredPanelHeight(rowsHeight: snoozedRowsHeight,
                                                   maxRowsHeight: metrics.scaled(Self.attentionRowsCap)).map { CGFloat($0) })
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(RowsHeightKey.self) { height in
            snoozedRowsHeight = height
        }
        .padding(6)
        .frame(width: metrics.scaled(360))
        .background(terminalColor)
        .presentationBackground(terminalColor)
    }

    private func snoozedRow(_ entry: AttentionEntry) -> some View {
        let row = SnoozedRow(entry)
        let returnText = library.snoozedReturn(entry)?.inText ?? ""
        let wakesParent = actions.snoozedMenu(row)?.wakesParent ?? false
        return SessionPopoverRow(
            title: library.attentionLabel(entry),
            subtitle: library.snoozedSubtitle(entry),
            remote: entry.session.remoteHost != nil,
            status: entry.session.agentIndicator.status,
            statusColorHex: entry.session.agentIndicator.color,
            statusShape: entry.session.agentIndicator.shape,
            foreground: chromeText,
            hoverColor: popoverHoverColor,
            accessibilityID: "snoozed-session-row",
            isEnabled: actions.canActOnSnoozed(row),
            accessory: { hovering in
                AnyView(snoozedRowAccessory(hovering: hovering, returnText: returnText,
                                            title: SessionSnooze.unsnoozeTitle(wakesParent: wakesParent)) {
                    actions.unsnooze(row)
                })
            },
            onSelect: { openSnoozed(row) }
        )
        .contextMenu { SnoozedActionsMenu(row: row, actions: actions) }
    }

    @ViewBuilder private func snoozedRowAccessory(hovering: Bool, returnText: String, title: String,
                                                  unsnooze: @escaping () -> Void) -> some View {
        let metrics = GhosttyApp.shared.interfaceMetrics
        if hovering {
            Button(title, action: unsnooze)
                .buttonStyle(.plain)
                .font(.system(size: metrics.secondary))
                .foregroundStyle(chromeText)
                .padding(.horizontal, metrics.scaled(6))
                .padding(.vertical, metrics.scaled(1))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(chromeText.opacity(0.5)))
                .accessibilityIdentifier("snoozed-unsnooze")
        } else {
            Text(returnText)
                .font(.system(size: metrics.secondary))
                .foregroundStyle(chromeText.opacity(0.6))
        }
    }

    /// openSnoozed closes the popover first and opens on the next turn, as the attention popover does.
    private func openSnoozed(_ row: SnoozedRow) {
        guard !pick.modalPending, actions.canActOnSnoozed(row) else { return }
        snoozedPopoverShown = false
        DispatchQueue.main.async { actions.openSnoozed(row) }
    }

    var allSnoozedNote: some View {
        let count = store.snoozedSessions().count
        return VStack(spacing: 10) {
            Text(count == 1 ? "1 session snoozed" : "\(count) sessions snoozed")
                .foregroundStyle(.secondary)
            Button("Show Snoozed…") { actions.toggleSnoozedPalette() }
                .accessibilityIdentifier("show-snoozed")
        }
    }
}
