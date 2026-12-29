import AppKit
import SwiftUI

extension View {
    // only for the view that takes the click: nested setters flicker
    func pointer(_ cursor: NSCursor) -> some View { modifier(PagePointer(cursor: cursor)) }
}

extension EnvironmentValues {
    /// showsPointer is false for a page's strip while something covers it; a control inside the page asks the page.
    @Entry var showsPointer = true
}

extension NativeTextView {
    // a hit test from the window can answer with a hidden session's page: all of them are mounted at the same place
    func viewUnderPointer(at point: NSPoint) -> NSView? {
        takesPointer && !isUnderChrome(at: point) ? hitTest(superview?.convert(point, from: nil) ?? point) : nil
    }

    /// host is the card, list, panel or other direct part of the page that `view` is in.
    func host(of view: NSView) -> NSView? { sequence(first: view, next: \.superview).first { $0.superview === self || $0.superview === body } }
}

extension NSView {
    var enclosingPage: NativeTextView? { sequence(first: self, next: \.superview).lazy.compactMap { $0 as? NativeTextView }.first }

    /// isUnderChrome is whether an ask or a resize handle lies over part of the page there.
    func isUnderChrome(at point: NSPoint) -> Bool {
        guard let window else { return true }
        return isOnSplitDivider(at: point) || SidebarHandle.covers(point, in: window) || HudLinkClick.askCovers(point, in: window)
    }

    // tracking areas still fire under a covering view
    func isOnTop(at point: NSPoint) -> Bool { enclosingPage?.viewUnderPointer(at: point) === self }

    /// setPointer shows `cursor` for a move over the view, twice for the reason `PagePointer` does.
    func setPointer(_ cursor: NSCursor) {
        cursor.set()
        DispatchQueue.main.async { [weak self] in
            if let self, let window, isOnTop(at: window.mouseLocationOutsideOfEventStream) { cursor.set() }
        }
    }
}

// set at every move and again a turn later: on the way in, the hosting view and the page's text set theirs after the first
private struct PagePointer: ViewModifier {
    let cursor: NSCursor
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.showsPointer) private var showsPointer
    @State private var anchor = PointerAnchor()
    @State private var hovered = false
    // whether the pointer has this control's shape, which it takes back on leaving
    @State private var painted = false

    func body(content: Content) -> some View {
        content
            .background { PointerAnchorHost(anchor: anchor) }
            .onContinuousHover { phase in
                guard case .active = phase else { return leave() }
                hovered = true
                set()
                DispatchQueue.main.async { if hovered { set() } }
            }
            .onChange(of: isEnabled) { if hovered { set() } }
            .onDisappear { leave() }
    }

    private func set() {
        painted = showsPointer && anchor.ownsPointer
        if painted { (isEnabled ? cursor : .arrow).set() }
    }

    private func leave() {
        hovered = false
        if painted, showsPointer, anchor.pageShows { NSCursor.arrow.set() }
        painted = false
    }
}

/// PointerAnchor is the AppKit view behind a control, which tells the page it is in and what covers it there.
private final class PointerAnchor: NSView {
    // kept past the control's removal from the page, when it still has its shape to take back
    private weak var page: NativeTextView?
    private var inPage = false

    var pageShows: Bool { !inPage || page?.takesPointer == true }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// ownsPointer is whether the pointer is over the card, list or panel the control is in. Outside a page SwiftUI answers.
    var ownsPointer: Bool {
        guard let window, !isUnderChrome(at: window.mouseLocationOutsideOfEventStream) else { return false }
        page = enclosingPage
        inPage = page != nil
        guard let page else { return true }
        guard let host = page.host(of: self) else { return false }
        return page.viewUnderPointer(at: window.mouseLocationOutsideOfEventStream)?.isDescendant(of: host) == true
    }
}

private struct PointerAnchorHost: NSViewRepresentable {
    let anchor: PointerAnchor

    func makeNSView(context _: Context) -> PointerAnchor { anchor }
    func updateNSView(_: PointerAnchor, context _: Context) {}
}

/// SidebarHandle marks the sidebar's resize handle, which overhangs the page beside it.
struct SidebarHandle: NSViewRepresentable {
    final class MarkerView: NSView {
        override func hitTest(_: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { SidebarHandle.shown.remove(self) } else { SidebarHandle.shown.add(self) }
        }
    }

    private static let shown = NSHashTable<MarkerView>.weakObjects()

    static func covers(_ point: NSPoint, in window: NSWindow) -> Bool {
        shown.allObjects.contains { $0.window === window && $0.bounds.contains($0.convert(point, from: nil)) }
    }

    func makeNSView(context _: Context) -> MarkerView { MarkerView() }
    func updateNSView(_: MarkerView, context _: Context) {}
}
