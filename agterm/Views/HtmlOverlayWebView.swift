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
    var viewer = false
    /// refusesFocus keeps a sidebar panel's page off the keyboard: clicks reach the page, keys stay where they were.
    var refusesFocus = false
    /// loadFailed reads the model live: a failed page's keys are agterm's, see `control-api.md`
    var loadFailed: (() -> Bool)?
    /// fileDrop takes the files and images dropped or pasted on a page opened with `--accept-files`; nil on any other.
    var fileDrop: HtmlOverlayFileDrop?
    private var parkedDragTypes: [NSPasteboard.PasteboardType] = []
    private var menuPaste: HtmlOverlayMenuPaste?
    private var dropsEnabled = true
    private var droppedKeys = Set<UInt16>()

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

    /// deferFocusToAsk hands the keyboard to a pending ask or picker that owns this page's slot, as a pane
    /// terminal does, and returns true when it did.
    func deferFocusToAsk(in session: Session) -> Bool {
        let pane = OverlayPane.allCases.first { session.paneOverlay($0)?.html?.id == pageID }
        guard GhosttySurfaceView.pickOwnsFocus(in: window, session: session, pane: pane) else { return false }
        AskKeyCatcher.KeyCatcherView.sessionCatchers.object(forKey: session.id as NSUUID)?.grabFocus()
        return true
    }

    var holdsFocus: Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil else { return }
        fileDrop?.detached()
        onDetach?()
    }

    private static let suppressFocusRequestsSelector = NSSelectorFromString("_setShouldSuppressFirstResponderChanges:")

    static var canSuppressFocusRequests: Bool { WKWebView.instancesRespond(to: suppressFocusRequestsSelector) }
    static let focusSuppressionUnavailable = "this macOS cannot keep a sidebar panel's page off the keyboard"

    // a page focusing its own element (autofocus, focus()) makes WebKit call the window's makeFirstResponder, which
    // takes the keyboard from the terminal before refusing here can help; only this private switch stops the call
    func suppressFocusRequests() {
        guard Self.canSuppressFocusRequests else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        let setter = unsafeBitCast(method(for: Self.suppressFocusRequestsSelector), to: Setter.self)
        setter(self, Self.suppressFocusRequestsSelector, true)
    }

    override var acceptsFirstResponder: Bool { refusesFocus ? false : super.acceptsFirstResponder }

    override var canBecomeKeyView: Bool { refusesFocus ? false : super.canBecomeKeyView }

    override func becomeFirstResponder() -> Bool {
        if refusesFocus { return false }
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    // a dropped or pasted file reaches the page's script with its contents, so a drag or paste carrying files
    // is refused while text and links still go through; in a terminal the same paste gives only a path. An
    // accepting page takes what a pane would take as files or an image, and hands its script only their paths.
    // A failed page refuses every drop rather than declining the lookup, which would hand it to the terminal behind
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if loadFailed?() == true { return [] }
        if accepts(sender.draggingPasteboard) { return .copy }
        return Self.carriesFiles(sender.draggingPasteboard) ? [] : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if loadFailed?() == true { return [] }
        if accepts(sender.draggingPasteboard) { return .copy }
        return Self.carriesFiles(sender.draggingPasteboard) ? [] : super.draggingUpdated(sender)
    }

    // the drag pasteboard is gone once this returns, so the offer and the point are read here
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if loadFailed?() == true { return false }
        if let fileDrop, accepts(sender.draggingPasteboard) {
            return fileDrop.take(GhosttyCallbacks.pasteOffer(sender.draggingPasteboard), kind: .drop, point: pagePoint(sender))
        }
        return Self.carriesFiles(sender.draggingPasteboard) ? false : super.performDragOperation(sender)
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
        guard !Self.carriesFiles(pasteboard), let method = class_getInstanceMethod(WKWebView.self, selector) else { return false }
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
    // files any other way, which is refused; only the rest goes on to WebKit
    fileprivate func interceptsPaste() -> Bool {
        if let fileDrop, accepts(.general) {
            _ = fileDrop.take(GhosttyCallbacks.pasteOffer(.general), kind: .paste, point: nil)
            return true
        }
        guard Self.carriesFiles(.general) else { return false }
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
        let promises = Set(NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        return pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pasteboard.types?.contains(where: promises.contains) == true
    }

    override func keyDown(with event: NSEvent) {
        onUserInput?()
        // a viewer steps back one layer per press, so a held cancel's repeats never reach the page
        if viewer, event.isARepeat, Self.cancels(event) { return }
        guard loadFailed?() == true else {
            droppedKeys.remove(event.keyCode)
            return super.keyDown(with: event)
        }
        droppedKeys.insert(event.keyCode)
        if Self.cancels(event, failed: true) { onCancel?() }
    }

    // a release is dropped when the last press of its key was
    override func keyUp(with event: NSEvent) {
        if droppedKeys.remove(event.keyCode) == nil { super.keyUp(with: event) }
    }

    // the stock Edit items (cut, copy, paste, select all, spelling) act on the first responder, so a failed page disables them
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        loadFailed?() != true && super.validateUserInterfaceItem(item)
    }

    // ⌘. arrives as a key equivalent, which every view in the window is offered, so only the focused page takes it
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if refusesFocus { return false }
        let failed = loadFailed?() == true
        guard Self.cancels(event, failed: failed), window?.firstResponder === self else {
            return failed ? false : super.performKeyEquivalent(with: event)
        }
        if viewer, event.isARepeat { return true }
        guard failed else { return super.performKeyEquivalent(with: event) }
        onCancel?()
        return true
    }

    // the two chords AppKit sends as cancelOperation:; a failed page handles bare Esc and reads ⌘. from the Command table,
    // since layouts like Dvorak - QWERTY ⌘ put period on a different key in that table
    private static func cancels(_ event: NSEvent, failed: Bool = false) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 53 { return !failed || held.isEmpty }
        return held == .command && (failed ? event.characters : event.charactersIgnoringModifiers) == "."
    }

    // an Esc the page leaves unhandled comes back from WebKit as cancelOperation:; it never goes up the responder
    // chain, where the window's own handler takes a full-screen window out of full screen. macOS 26 can also send an
    // unclaimed ⌘. here without a keyDown, so a failed page relies on its own key checks
    override func cancelOperation(_ sender: Any?) {
        if loadFailed?() != true { onCancel?() }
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
