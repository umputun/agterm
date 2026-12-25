import agtermCore
import AppKit
import SwiftUI

/// SnoozedRow names one snoozed session of an open window by ids, so a menu or popover built earlier rechecks the
/// window and session when it runs.
struct SnoozedRow: Hashable {
    let windowID: WindowInfo.ID
    let sessionID: UUID

    init(windowID: WindowInfo.ID, sessionID: UUID) {
        self.windowID = windowID
        self.sessionID = sessionID
    }

    @MainActor init(_ entry: AttentionEntry) {
        self.init(windowID: entry.window.id, sessionID: entry.session.id)
    }
}

/// SnoozedMenu is what a snoozed row's actions menu offers, read once when the menu is built.
struct SnoozedMenu {
    /// owner is the session Snooze for and Wake Mode change: the row's own, or the snoozed parent hiding it.
    let owner: UUID
    let editsParent: Bool
    /// wakesParent says Unsnooze also ends the parent's snooze, and with it every companion that snooze hides.
    let wakesParent: Bool
    let mode: SnoozeWakeMode?
}

extension AppActions {
    /// snoozeSessions snoozes `ids` in `store` for the preset `name`, with one return time for all of them.
    func snoozeSessions(_ ids: [UUID], preset name: String, in store: AppStore) {
        guard let seconds = SessionSnooze.preset(name) else { return }
        store.snooze(ids, until: Date().addingTimeInterval(seconds))
        if store === self.store { focusActiveSession() }
    }

    func snoozeActiveSession(preset name: String) {
        guard uiActionsEnabled, let store, let id = store.selectedSessionID else { return }
        snoozeSessions([id], preset: name, in: store)
    }

    var hasSnoozedAcrossWindows: Bool { !library.snoozedAcrossWindows.isEmpty }

    /// canActOnSnoozed says the row is still snoozed and its window takes input; a list left open past a return
    /// renders the row inert.
    func canActOnSnoozed(_ row: SnoozedRow) -> Bool {
        canSelectAttention(windowID: row.windowID, sessionID: row.sessionID) && snoozeOwner(of: row) != nil
    }

    /// openSnoozed raises the row's window and opens it, which wakes it when its delivery is held.
    func openSnoozed(_ row: SnoozedRow) {
        guard canActOnSnoozed(row) else { return }
        selectAttention(windowID: row.windowID, sessionID: row.sessionID, keepingChosenPane: true)
    }

    func unsnooze(_ row: SnoozedRow) {
        guard canActOnSnoozed(row), let store = library.store(for: row.windowID) else { return }
        store.unsnooze([row.sessionID])
    }

    /// snoozeAgain gives `owner`'s snooze a new return time, unless the snooze the menu named has ended since.
    func snoozeAgain(_ row: SnoozedRow, owner: UUID, preset name: String) {
        guard canActOnSnoozed(row), let found = snoozeOwner(of: row), found.owner.id == owner else { return }
        snoozeSessions([owner], preset: name, in: found.store)
    }

    func setSnoozeMode(_ row: SnoozedRow, owner: UUID, mode: SnoozeWakeMode) {
        guard canActOnSnoozed(row), let found = snoozeOwner(of: row), found.owner.id == owner else { return }
        found.store.setSnoozeMode(owner, mode: mode)
    }

    func snoozedMenu(_ row: SnoozedRow) -> SnoozedMenu? {
        guard let found = snoozeOwner(of: row), let session = found.store.session(withID: row.sessionID) else { return nil }
        return SnoozedMenu(owner: found.owner.id, editsParent: found.owner.id != row.sessionID,
                           wakesParent: found.store.hasSnoozedParent(session), mode: found.store.snoozeMode(of: found.owner))
    }

    private func snoozeOwner(of row: SnoozedRow) -> (store: AppStore, owner: Session)? {
        guard let store = library.store(for: row.windowID), let session = store.session(withID: row.sessionID),
              let owner = store.snoozeOwner(of: session) else { return nil }
        return (store, owner)
    }

    // MARK: - Go to Snoozed

    func toggleSnoozedPalette() {
        guard !terminalZoomActive, !pickActive(for: library.activeWindowID) else { return }
        palette?.toggle(.snoozed)
    }

    func openSnoozedPalette() {
        openDeferred(.snoozed)
    }

    /// snoozedDetail is a snoozed entry's subtitle with its return time, for the palette and Navigate ▸ Snoozed.
    func snoozedDetail(_ entry: AttentionEntry) -> String {
        [library.snoozedSubtitle(entry), library.snoozedReturn(entry)?.backText ?? ""].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// paletteSnoozed lists every open window's snoozed sessions, soonest return first.
    func paletteSnoozed() -> [PaletteItem] {
        library.snoozedAcrossWindows.map { entry in
            let row = SnoozedRow(entry)
            return PaletteItem(id: entry.session.id.uuidString, title: library.attentionLabel(entry),
                               subtitle: snoozedDetail(entry),
                               indicator: { [weak session = entry.session] in session?.agentIndicator ?? AgentIndicator() },
                               isEnabled: { [weak self] in self?.canActOnSnoozed(row) ?? false },
                               actionsMenu: { [weak self] in self?.snoozedActionsMenu(row) ?? NSMenu() },
                               run: { [weak self] in DispatchQueue.main.async { self?.openSnoozed(row) } })
        }
    }

    /// snoozedActionsMenu is the row's actions as an AppKit menu, for ⌥Return in the palette.
    func snoozedActionsMenu(_ row: SnoozedRow) -> NSMenu {
        let menu = NSMenu()
        guard let model = snoozedMenu(row) else { return menu }
        menu.autoenablesItems = false
        menu.addItem(SnoozeMenuTarget.item(SessionSnooze.unsnoozeTitle(wakesParent: model.wakesParent)) { [weak self] in
            self?.unsnooze(row)
        })
        menu.addItem(.separator())
        let again = NSMenuItem(title: SessionSnooze.snoozeForTitle(editsParent: model.editsParent), action: nil, keyEquivalent: "")
        again.submenu = NSMenu()
        for preset in SessionSnooze.presets {
            again.submenu?.addItem(SnoozeMenuTarget.item(SessionSnooze.presetTitle(preset.name)) { [weak self] in
                self?.snoozeAgain(row, owner: model.owner, preset: preset.name)
            })
        }
        menu.addItem(again)
        let mode = NSMenuItem(title: SessionSnooze.wakeModeTitle(editsParent: model.editsParent), action: nil, keyEquivalent: "")
        mode.submenu = NSMenu()
        for option in SnoozeWakeMode.allCases {
            let item = SnoozeMenuTarget.item(option.title) { [weak self] in self?.setSnoozeMode(row, owner: model.owner, mode: option) }
            item.state = option == model.mode ? .on : .off
            mode.submenu?.addItem(item)
        }
        menu.addItem(mode)
        return menu
    }
}

/// SnoozeMenuTarget runs one AppKit menu item's closure. `NSMenuItem.target` is weak, so the item also holds it as
/// `representedObject`.
@MainActor
final class SnoozeMenuTarget: NSObject {
    private let action: () -> Void

    private init(_ action: @escaping () -> Void) {
        self.action = action
    }

    static func item(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let target = SnoozeMenuTarget(action)
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }

    @objc private func run(_: Any?) {
        action()
    }
}

/// SnoozedActionsMenu is a snoozed row's actions as SwiftUI menu content, for Navigate ▸ Snoozed and the title-bar
/// popover's context menu.
struct SnoozedActionsMenu: View {
    let row: SnoozedRow
    let actions: AppActions

    var body: some View {
        if let model = actions.snoozedMenu(row) {
            Button(SessionSnooze.unsnoozeTitle(wakesParent: model.wakesParent)) { actions.unsnooze(row) }
            Divider()
            Menu(SessionSnooze.snoozeForTitle(editsParent: model.editsParent)) {
                ForEach(SessionSnooze.presets, id: \.name) { preset in
                    Button(SessionSnooze.presetTitle(preset.name)) {
                        actions.snoozeAgain(row, owner: model.owner, preset: preset.name)
                    }
                }
            }
            Menu(SessionSnooze.wakeModeTitle(editsParent: model.editsParent)) {
                ForEach(SnoozeWakeMode.allCases, id: \.self) { mode in
                    Toggle(mode.title, isOn: Binding(get: { model.mode == mode },
                                                     set: { _ in actions.setSnoozeMode(row, owner: model.owner, mode: mode) }))
                }
            }
        }
    }
}
