import agtermCore
import AppKit
import SwiftUI

struct FooterAddSessionButton: NSViewRepresentable {
    let tint: NSColor
    let openDirectoryEnabled: Bool
    let newSession: () -> Void
    let openDirectory: () -> Void

    func makeNSView(context: Context) -> MenuButton {
        let button = MenuButton()
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: MenuButton, context: Context) {
        button.isEnabled = context.environment.isEnabled
        button.contentTintColor = tint
        button.openDirectoryEnabled = openDirectoryEnabled
        button.newSession = newSession
        button.openDirectory = openDirectory
    }

    final class MenuButton: NSButton {
        var openDirectoryEnabled = true
        var newSession: () -> Void = {}
        var openDirectory: () -> Void = {}

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            isBordered = false
            image = NSImage(systemSymbolName: InterfaceElement.newSession.symbolName!, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: NSFont.systemFontSize, weight: .regular))
            image?.isTemplate = true
            imagePosition = .imageOnly
            target = self
            action = #selector(showMenu(_:))
            setAccessibilityRole(.menuButton)
            setAccessibilityLabel("Add session")
            setAccessibilityIdentifier("add-session")
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        // opening on mouse-down keeps press, drag and release picking an item, as a pull-down menu does.
        override func mouseDown(with _: NSEvent) {
            guard isEnabled else { return }
            showMenu(self)
        }

        @objc private func showMenu(_: Any?) {
            guard let window else { return }
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(withTitle: "New Session", action: #selector(chooseNewSession(_:)), keyEquivalent: "").target = self
            let open = menu.addItem(withTitle: "Open Directory…", action: #selector(chooseOpenDirectory(_:)), keyEquivalent: "")
            open.target = self
            open.isEnabled = openDirectoryEnabled
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            let center = NSPoint(x: anchor.midX, y: anchor.midY)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? window.screen else { return }
            let top = WindowGeometry.popUpMenuTop(anchorMinY: anchor.minY, anchorMaxY: anchor.maxY,
                                                  menuHeight: menu.size.height, screenMinY: screen.frame.minY)
            highlight(true)
            defer { highlight(false) }
            menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: top), in: nil)
        }

        @objc private func chooseNewSession(_: Any?) { newSession() }

        @objc private func chooseOpenDirectory(_: Any?) { openDirectory() }
    }
}
