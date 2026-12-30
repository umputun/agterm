import AppKit
import agtermCore
import SwiftUI

/// FilesView is a Files page's view: the tree, the handle between, and the file's own view over the message shown without
/// one. It is the first responder while the tree has the keys.
@MainActor
final class FilesView: NSView, OverlayPageView, ListDividerHost {
    private let model: FilesModel
    let tree: NSHostingView<FilesTreeView>
    private let message: NSHostingView<FilesMessage>
    private let divider = ListDivider()
    private var file: NSView?
    private var cards: FilesCards?
    private var droppedKeys = Set<UInt16>()
    private var dropsEnabled = false
    var onKey: ((NSEvent) -> Bool)?
    var onCancel: (() -> Void)?
    var onFocus: (() -> Void)?
    var onUserInput: (() -> Void)?
    /// onSubmit is ⌘↵ or ⌃↵ anywhere on the page; true when a review took it.
    var onSubmit: ((NSEvent) -> Bool)?
    /// pageHidden is true while the failure covers the page.
    var pageHidden: (() -> Bool)?
    var filterFocused = false { didSet { markFocus() } }
    private var treeFocused = false { didSet { markFocus() } }
    var showsFile = false { didSet { file?.isHidden = !showsFile } }
    var takesPointer: Bool { model.takesPointer }

    init(model: FilesModel) {
        self.model = model
        tree = NSHostingView(rootView: FilesTreeView(model: model))
        message = NSHostingView(rootView: FilesMessage(model: model))
        super.init(frame: .zero)
        clipsToBounds = true
        tree.sizingOptions = []
        message.sizingOptions = []
        addSubview(message)
        divider.follow(tree, in: self, above: message)
        paint()
    }

    required init?(coder: NSCoder) { nil }

    /// switches is true for the key that moves between the tree and the file.
    static func switches(_ event: NSEvent) -> Bool {
        event.keyCode == 48 && event.modifierFlags.isDisjoint(with: [.command, .control, .option])
    }

    func setFile(_ view: NSView?) {
        file?.removeFromSuperview()
        file = view
        showsFile = false
        guard let view else { return }
        addSubview(view, positioned: .above, relativeTo: message)
        // changes already at hand are shown before the next layout pass, and their first jump needs the page's height
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// setCards puts a review's cards above the file.
    func setCards(_ text: NativeTextView?) {
        cards?.removeFromSuperview()
        cards = text.map(FilesCards.init)
        if let cards { addSubview(cards, positioned: .above, relativeTo: nil) }
        needsLayout = true
    }

    func paint() { appearance = NSAppearance(named: model.theme.syntax.isDark ? .darkAqua : .aqua) }

    private func markFocus() {
        let focused = treeFocused || filterFocused
        if model.focused != focused { model.focused = focused }
    }

    override func layout() {
        super.layout()
        let width = ListWidth.shared.drawn(in: bounds.width), rest = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
        divider.place(tree, width: width, height: bounds.height)
        let top = min(cards?.height(at: rest.width) ?? 0, (rest.height / 2).rounded()), below = NSRect(x: rest.minX, y: 0, width: rest.width, height: rest.height - top)
        cards?.frame = NSRect(x: rest.minX, y: below.maxY, width: rest.width, height: top)
        message.frame = below
        file?.frame = below
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        treeFocused = true
        onFocus?()
        return true
    }

    override func resignFirstResponder() -> Bool {
        treeFocused = false
        return true
    }

    override func keyDown(with event: NSEvent) {
        onUserInput?()
        if event.isARepeat, HtmlOverlayWebView.cancels(event) { return }
        guard HtmlOverlayWebView.drops(event, hidden: pageHidden?() == true, keys: &droppedKeys) else {
            if onKey?(event) != true { interpretKeyEvents([event]) }
            return
        }
        if HtmlOverlayWebView.cancels(event, hidden: true) { onCancel?() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let focused = window?.firstResponder as? NSView
        // this runs ahead of a note's editor, which leaves the key to a character being composed
        let composing = (focused as? NSTextView)?.hasMarkedText() == true
        if focused?.isDescendant(of: self) == true, !composing, pageHidden?() != true, onSubmit?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if droppedKeys.remove(event.keyCode) == nil { super.keyUp(with: event) }
    }

    // a key with no use here is dropped without the system's beep, as the text's own unused keys are
    override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) { cancelOperation(nil) }
    }

    override func insertText(_: Any) {}

    override func cancelOperation(_: Any?) {
        guard window?.firstResponder === self else { return }
        onCancel?()
    }

    func setDropsEnabled(_ enabled: Bool) {
        guard enabled != dropsEnabled else { return }
        dropsEnabled = enabled
        if enabled { registerForDraggedTypes(NativeTextView.dropTypes) } else { unregisterDraggedTypes() }
    }

    // a shown page takes no drop, and refusing here keeps it from the terminal beneath
    override func draggingEntered(_: any NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_: any NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_: any NSDraggingInfo) -> Bool { false }
}
