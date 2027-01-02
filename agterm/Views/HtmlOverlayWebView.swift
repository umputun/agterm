import AppKit
import WebKit
import agtermCore

/// HtmlOverlayWebView reports focus and input to the model: a click on a pane page moves split focus like a
/// click on a pane program does, and typing counts as activity so auto-follow cannot switch sessions.
final class HtmlOverlayWebView: WKWebView {
    var pageID: UUID?
    var onFocus: (() -> Void)?
    var onClick: (() -> Void)?
    var onUserInput: (() -> Void)?
    var onDetach: (() -> Void)?
    var onCancel: (() -> Void)?
    var takesCtrlTab: (() -> Bool)?
    var takesKeysFirst: (() -> Bool)?
    /// onKey takes a Files page's own keys before the page does.
    var onKey: ((NSEvent) -> Bool)?
    /// refusesFocus keeps a sidebar panel's page off the keyboard: clicks reach the page, keys stay where they were.
    var refusesFocus = false
    /// loadFailed reads the model live: a failed page's keys are agterm's, see `control-api.md`
    var loadFailed: (() -> Bool)?
    /// awaitsFirstContent reads `HtmlOverlay.awaitsFirstContent` live: the loading screen hides the page until then.
    var awaitsFirstContent: (() -> Bool)?
    /// fileDrop takes the files and images dropped or pasted on a page opened with `--accept-files`; nil on any other.
    var fileDrop: HtmlOverlayFileDrop?
    /// leavesFileDrops hands file drags to WebKit on a page opened with `--file-drops`; file promises stay refused.
    var leavesFileDrops = false
    /// toolTipsShown lets the page's `title` tooltips open; AppKit keeps them over whatever hides or covers the page.
    var toolTipsShown = false {
        didSet {
            guard toolTipsShown != oldValue else { return }
            if !toolTipsShown {
                removeAllToolTips()
            } else if let toolTipRect {
                addToolTip(toolTipRect, owner: self, userData: nil)
            }
        }
    }
    /// takesPointer stays true when an ask covers only part of the page.
    var takesPointer = true {
        didSet {
            guard takesPointer != oldValue else { return }
            setWebKit(Self.ignoreMouseMovesSelector, !takesPointer)
        }
    }
    /// toolTipRect is WebKit's last tooltip area: it registers one only when the title under the pointer changes.
    private var toolTipRect: NSRect?
    private var parkedDragTypes: [NSPasteboard.PasteboardType] = []
    private var menuPaste: HtmlOverlayMenuPaste?
    private var dropsEnabled = true
    private var dragInWebKit = false
    private var droppedKeys = Set<UInt16>()
    private var pageHidden: Bool { loadFailed?() == true || awaitsFirstContent?() == true }
    private static var senderKey: UInt8 = 0
    // stands for the view on an event, which a hung page's queue can hold forever
    private let sender = NSObject()

    /// cameBackLate is nil for a fresh press, and true once `responder` is no longer the page the key was sent to: WebKit
    /// returns a key its page left unused through `NSApp`, on the same event.
    static func cameBackLate(_ event: NSEvent, to responder: NSResponder?) -> Bool? {
        guard let sender = objc_getAssociatedObject(event, &senderKey) as? NSObject else { return nil }
        return sender !== (responder as? HtmlOverlayWebView)?.sender
    }

    private func markSent(_ event: NSEvent) {
        objc_setAssociatedObject(event, &Self.senderKey, sender, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// setDropsEnabled keeps a page that is not on screen out of drag-destination lookup, which SwiftUI
    /// opacity does not do; a rejecting `draggingEntered` would still swallow the drop.
    func setDropsEnabled(_ enabled: Bool) {
        dropsEnabled = enabled
        if enabled {
            guard !parkedDragTypes.isEmpty else { return }
            registerForDraggedTypes(parkedDragTypes)
            parkedDragTypes = []
        } else if !registeredDraggedTypes.isEmpty {
            parkedDragTypes = registeredDraggedTypes
            unregisterDraggedTypes()
        }
    }

    // a web view answers AppKit's drag-destination lookup for any point in its frame, whatever types it has
    // registered, so parking them is not enough: an off-screen page declines here and AppKit moves on to the views
    // stacked beneath it; the selector is absent from the headers, so forwarding uses the base IMP
    @objc(_hitTest:dragTypes:) func dragDestination(at point: UnsafeMutablePointer<NSPoint>, types: NSSet) -> NSView? {
        let selector = #selector(dragDestination(at:types:))
        guard dropsEnabled, let method = class_getInstanceMethod(WKWebView.self, selector) else { return nil }
        typealias Lookup = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSPoint>, NSSet) -> NSView?
        return unsafeBitCast(method_getImplementation(method), to: Lookup.self)(self, selector, point, types)
    }

    override func addToolTip(_ rect: NSRect, owner: Any, userData: UnsafeMutableRawPointer?) -> NSView.ToolTipTag {
        toolTipRect = rect
        return toolTipsShown ? super.addToolTip(rect, owner: owner, userData: userData) : 0
    }

    // of the tooltip tracking areas WebKit takes away only the one it added last; any other stays with a pointer to the
    // freed tooltip, and AppKit follows it at the next pointer move
    override func removeAllToolTips() {
        super.removeAllToolTips()
        for area in trackingAreas where (area.owner as? NSObject)?.className == "NSToolTipManager" { removeTrackingArea(area) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        fileDrop?.detached()
        onDetach?()
    }

    private static let suppressFocusRequestsSelector = NSSelectorFromString("_setShouldSuppressFirstResponderChanges:")
    // the tracking observer in WebKit 624 bypasses hit testing, so a covered page would set the pointer
    private static let ignoreMouseMovesSelector = NSSelectorFromString("_setIgnoresMouseMoveEvents:")

    static var canSuppressFocusRequests: Bool { WKWebView.instancesRespond(to: suppressFocusRequestsSelector) }
    static let focusSuppressionUnavailable = "this macOS cannot keep a sidebar panel's page off the keyboard"

    // a page focusing its own element (autofocus, focus()) makes WebKit call the window's makeFirstResponder, which
    // takes the keyboard from the terminal before refusing here can help; only this private switch stops the call
    func suppressFocusRequests() { setWebKit(Self.suppressFocusRequestsSelector, true) }

    private func setWebKit(_ selector: Selector, _ value: Bool) {
        guard responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method(for: selector), to: Setter.self)(self, selector, value)
    }

    override var acceptsFirstResponder: Bool { refusesFocus ? false : super.acceptsFirstResponder }

    override var canBecomeKeyView: Bool { refusesFocus ? false : super.canBecomeKeyView }

    override func becomeFirstResponder() -> Bool {
        if refusesFocus { return false }
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    // refusing in the lookup instead would hand the drop to the terminal behind the page
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isHidden(from: sender) { return [] }
        if accepts(sender.draggingPasteboard) { return .copy }
        return refusesDrag(sender.draggingPasteboard) ? [] : enterWebKit(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if isHidden(from: sender) {
            leaveWebKit(sender)
            return []
        }
        if accepts(sender.draggingPasteboard) { return .copy }
        if refusesDrag(sender.draggingPasteboard) { return [] }
        return dragInWebKit ? super.draggingUpdated(sender) : enterWebKit(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { leaveWebKit(sender) }

    private func enterWebKit(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragInWebKit = true
        return super.draggingEntered(sender)
    }

    // the page would keep its drop highlight under a cover; WebKit restores the drag's item count from its own
    // enter, so an exit without one zeroes it
    private func leaveWebKit(_ sender: (any NSDraggingInfo)?) {
        guard dragInWebKit else { return }
        dragInWebKit = false
        super.draggingExited(sender)
    }

    // the drag pasteboard is gone once this returns, so the offer and the point are read here
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if isHidden(from: sender) {
            leaveWebKit(sender)
            return false
        }
        dragInWebKit = false
        if let fileDrop, accepts(sender.draggingPasteboard) {
            return fileDrop.take(GhosttyCallbacks.pasteOffer(sender.draggingPasteboard), kind: .drop, point: pagePoint(sender))
        }
        return refusesDrag(sender.draggingPasteboard) ? false : super.performDragOperation(sender)
    }

    private func isHidden(from drag: any NSDraggingInfo) -> Bool {
        pageHidden || drag.isCovered
    }

    // the page's script reads a dropped file's contents, where a terminal gets only its path
    private func refusesDrag(_ pasteboard: NSPasteboard) -> Bool {
        leavesFileDrops ? Self.carriesPromises(pasteboard) : Self.carriesFiles(pasteboard)
    }

    private func accepts(_ pasteboard: NSPasteboard) -> Bool {
        fileDrop != nil && HtmlOverlayFileDrop.admits(pasteboard)
    }

    // the viewport point in CSS pixels: from the top left, at the page zoom
    private func pagePoint(_ sender: any NSDraggingInfo) -> CGPoint {
        let point = convert(sender.draggingLocation, from: nil)
        let top = isFlipped ? point.y : bounds.height - point.y
        return CGPoint(x: point.x / pageZoom, y: top / pageZoom)
    }

    // the paste selectors are absent from Swift's WKWebView interface, so forwarding uses the base IMP
    @objc(paste:) func pasteRefusingFiles(_ sender: Any?) {
        forwardPaste(#selector(pasteRefusingFiles(_:)), sender)
    }

    @objc(pasteAsPlainText:) func pasteAsPlainTextRefusingFiles(_ sender: Any?) {
        forwardPaste(#selector(pasteAsPlainTextRefusingFiles(_:)), sender)
    }

    @objc(readSelectionFromPasteboard:) func readSelection(from pasteboard: NSPasteboard) -> Bool {
        if let fileDrop, accepts(pasteboard) { return fileDrop.take(GhosttyCallbacks.pasteOffer(pasteboard), kind: .paste, point: nil) }
        let selector = #selector(readSelection(from:))
        guard !pageHidden, !Self.carriesFiles(pasteboard), let method = class_getInstanceMethod(WKWebView.self, selector) else { return false }
        typealias Read = @convention(c) (AnyObject, Selector, NSPasteboard) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: Read.self)(self, selector, pasteboard)
    }

    private func forwardPaste(_ selector: Selector, _ sender: Any?) {
        if interceptsPaste() { return }
        guard let method = class_getInstanceMethod(WKWebView.self, selector) else { return NSSound.beep() }
        typealias Paste = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        unsafeBitCast(method_getImplementation(method), to: Paste.self)(self, selector, sender as AnyObject?)
    }

    // a general-pasteboard paste is agterm's when its files reach an accepting page as paths, or when it carries
    // files any other way or the page is hidden, which is refused; only the rest goes on to WebKit
    fileprivate func interceptsPaste() -> Bool {
        if let fileDrop, accepts(.general) {
            _ = fileDrop.take(GhosttyCallbacks.pasteOffer(.general), kind: .paste, point: nil)
            return true
        }
        guard pageHidden || Self.carriesFiles(.general) else { return false }
        NSSound.beep()
        return true
    }

    // WebKit's context-menu Paste runs its own editor command and never reaches paste:, so a page points that item at
    // a forwarder that makes the paste selectors' decision and sends only the rest on to WebKit's own action
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let item = menu.items.first(where: { $0.identifier == Self.webKitPaste }), let action = item.action else { return }
        let paste = HtmlOverlayMenuPaste(view: self, target: item.target, action: action)
        menuPaste = paste
        item.target = paste
        item.action = #selector(HtmlOverlayMenuPaste.paste(_:))
    }

    private static let webKitPaste = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierPaste")

    private static func carriesFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) || carriesPromises(pasteboard)
    }

    private static func carriesPromises(_ pasteboard: NSPasteboard) -> Bool {
        let promises = Set(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        return pasteboard.types?.contains(where: promises.contains) == true
    }

    override func keyDown(with event: NSEvent) {
        onUserInput?()
        // a held cancel must not dismiss the page after its first press closed a layer inside it
        if onCancel != nil, event.isARepeat, Self.cancels(event) { return }
        guard Self.drops(event, hidden: pageHidden, keys: &droppedKeys) else {
            if onKey?(event) == true { return }
            markSent(event)
            return super.keyDown(with: event)
        }
        if Self.cancels(event, hidden: true) { onCancel?() }
    }

    override func keyUp(with event: NSEvent) {
        if droppedKeys.remove(event.keyCode) == nil, !pageHidden { super.keyUp(with: event) }
    }

    override func flagsChanged(with event: NSEvent) {
        if !pageHidden { super.flagsChanged(with: event) }
    }

    // the stock Edit items (cut, copy, paste, select all, spelling) act on the first responder, so a hidden page disables
    // them; Paste stays while it loads, since a disabled item would swallow the refusal an accepting page reports
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let pastes = [#selector(pasteRefusingFiles(_:)), #selector(pasteAsPlainTextRefusingFiles(_:))].contains(item.action)
        if pastes ? loadFailed?() == true : pageHidden { return false }
        return super.validateUserInterfaceItem(item)
    }

    // ⌘. arrives as a key equivalent, which every view in the window is offered, so only the focused page takes it
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if refusesFocus { return false }
        let hidden = pageHidden, focused = window?.firstResponder === self
        // claimed, or the menu would run a dropped chord's repeats
        if focused, Self.drops(event, hidden: hidden, keys: &droppedKeys), !hidden { return true }
        if focused { markSent(event) }
        guard Self.cancels(event, hidden: hidden), focused else {
            return hidden ? false : super.performKeyEquivalent(with: event)
        }
        if onCancel != nil, event.isARepeat { return true }
        guard hidden else { return super.performKeyEquivalent(with: event) }
        onCancel?()
        return true
    }

    // a key held while the page appears stays dropped until its next fresh press
    static func drops(_ event: NSEvent, hidden: Bool, keys: inout Set<UInt16>) -> Bool {
        guard hidden || (event.isARepeat && keys.contains(event.keyCode)) else {
            keys.remove(event.keyCode)
            return false
        }
        keys.insert(event.keyCode)
        return true
    }

    // the two chords AppKit sends as cancelOperation:; a hidden page handles bare Esc and reads ⌘. from the Command table,
    // since layouts like Dvorak - QWERTY ⌘ put period on a different key in that table
    static func cancels(_ event: NSEvent, hidden: Bool = false) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 { return !hidden || held.isEmpty }
        return held == .command && (hidden ? event.characters : event.charactersIgnoringModifiers) == "."
    }

    // an Esc the page leaves unhandled comes back from WebKit as cancelOperation:; it never goes up the responder
    // chain, where the window's own handler takes a full-screen window out of full screen. macOS 26 can also send an
    // unclaimed ⌘. here without a keyDown, so a hidden page relies on its own key checks
    override func cancelOperation(_ sender: Any?) {
        if !pageHidden { onCancel?() }
    }

    // macOS binds Ctrl-Tab to these commands, and WebKit sends them here for a press the page left unused
    @objc func selectNextKeyView(_ sender: Any?) {
        guard takesCtrlTab != nil else { return window?.selectNextKeyView(sender) ?? () }
        HtmlOverlayRegistry.shared.returnCtrlTab?(self, false)
    }

    @objc func selectPreviousKeyView(_ sender: Any?) {
        guard takesCtrlTab != nil else { return window?.selectPreviousKeyView(sender) ?? () }
        HtmlOverlayRegistry.shared.returnCtrlTab?(self, true)
    }

    override func mouseDown(with event: NSEvent) {
        onUserInput?()
        onFocus?()
        onClick?()
        super.mouseDown(with: event)
    }
}

/// HtmlOverlayMenuPaste stands in for WebKit's Paste item on a page. The item holds its target weakly,
/// so the web view keeps it, and WebKit's own target and action stay strong here for every other paste.
@MainActor
private final class HtmlOverlayMenuPaste: NSObject, NSMenuItemValidation {
    private weak var view: HtmlOverlayWebView?
    private let target: AnyObject?
    private let action: Selector

    init(view: HtmlOverlayWebView, target: AnyObject?, action: Selector) {
        self.view = view
        self.target = target
        self.action = action
    }

    @objc func paste(_ sender: NSMenuItem) {
        if view?.interceptsPaste() == true { return }
        NSApp.sendAction(action, to: target, from: sender)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.isEnabled
    }
}
