import AppKit
import SwiftUI
import agtermCore

/// The marker takes no hits. The local monitor handles only link chords, leaving input with the pane.
struct HudLinkMarker: NSViewRepresentable {
    let model: LinkHoverModel
    let target: HudLinkClick.Target

    final class Marker: NSView {
        weak var model: LinkHoverModel?
        var target: HudLinkClick.Target?
        func showLabel() {
            if let target { model?.label = LinkHover.label(for: target.raw) { _ in nil } }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            HudLinkClick.track(self, window != nil)
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        let changed = view.target != target || view.model !== model
        view.model = model
        view.target = target
        guard changed, HudLinkClick.hovered === view else { return }
        // Publish after SwiftUI finishes updating. The pointer may have left or the link changed again.
        DispatchQueue.main.async { [weak view] in
            guard let view, HudLinkClick.hovered === view else { return }
            view.showLabel()
        }
    }
}

@MainActor
enum HudLinkClick {
    struct Target: Equatable {
        let raw: String
        let source: LinkPolicy.ClickSource
    }

    struct Segment {
        var runs: [HudMarkdown.Run]
        let target: Target?
    }

    /// Keep a Markdown label's destination even when its visible text looks like another URL.
    static func segments(_ row: [HudMarkdown.Run]) -> [Segment] {
        var parts: [Segment] = []
        for run in row {
            let source: LinkPolicy.ClickSource = run.style.contains(.detectedLink) ? .detected : .osc8
            let target = run.link.map { Target(raw: $0, source: source) }
            if let last = parts.indices.last, parts[last].target == target {
                parts[last].runs.append(run)
            } else {
                parts.append(Segment(runs: [run], target: target))
            }
        }
        return parts
    }

    private static let panels = NSHashTable<HudLinkMarker.Marker>.weakObjects()
    private static var monitor: Any?
    private static weak var pressed: HudLinkMarker.Marker?
    private static var pressedTarget: Target?
    private(set) static weak var hovered: HudLinkMarker.Marker?
    static var ownsCursor: Bool { hovered != nil }

    /// A panel freed while tracked leaves the monitor installed, which costs nothing: `panels` is weak.
    static func track(_ panel: HudLinkMarker.Marker, _ tracked: Bool) {
        guard tracked else {
            panels.remove(panel)
            if hovered === panel {
                hovered = nil
                panel.model?.label = nil
                NSCursor.iBeam.set()
            }
            return
        }
        panels.add(panel)
        guard monitor == nil else { return }
        // mouseExited comes from the pane beneath: its tracking area is the only report that the pointer
        // left the window from over a panel
        let events: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .mouseMoved, .mouseExited, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            if event.type != .leftMouseDown, event.type != .leftMouseUp {
                hover(event)
                return event
            }
            return consumes(event) ? nil : event
        }
    }

    static func hover(_ event: NSEvent) {
        let point = event.type == .flagsChanged ? event.window?.mouseLocationOutsideOfEventStream : event.locationInWindow
        let marker = isLinkChord(event.modifierFlags) && event.type != .mouseExited
            ? point.flatMap { panel(in: event.window, at: $0) } : nil
        let owned = ownsCursor
        if hovered !== marker { hovered?.model?.label = nil }
        hovered = marker
        marker?.showLabel()
        guard owned || ownsCursor else { return }
        DispatchQueue.main.async {
            if ownsCursor { NSCursor.pointingHand.set() } else if owned { NSCursor.iBeam.set() }
        }
    }

    static func consumes(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseUp {
            guard let target = pressedTarget else { return false }
            defer { pressed = nil; pressedTarget = nil }
            guard let pressed, pressed.target == target, isLinkChord(event.modifierFlags),
                  panel(in: event.window, at: event.locationInWindow) === pressed else { return true }
            let intent: LinkPolicy.ClickIntent = event.modifierFlags.contains(.option) ? .reveal : .normal
            LinkOpener.shared.follow(target.raw, from: .hud, pane: nil, cwd: nil,
                                     gesture: .init(intent: intent, source: target.source))
            return true
        }
        guard event.type == .leftMouseDown, isLinkChord(event.modifierFlags),
              let marker = panel(in: event.window, at: event.locationInWindow) else { return false }
        pressed = marker
        pressedTarget = marker.target
        return true
    }

    private static func isLinkChord(_ flags: NSEvent.ModifierFlags) -> Bool {
        let held = flags.intersection([.command, .shift, .control, .option])
        return held == .command || held == [.command, .option]
    }

    /// A terminal ask has its own slot and is drawn above the HUD, so a click on it is the ask's.
    private static func askCovers(_ point: NSPoint, in window: NSWindow) -> Bool {
        let catchers = AskKeyCatcher.KeyCatcherView.sessionCatchers.objectEnumerator()?.allObjects ?? []
        return catchers.contains { entry in
            guard let catcher = entry as? AskKeyCatcher.KeyCatcherView, catcher.window === window,
                  catcher.sessionInput?.visible == true else { return false }
            return catcher.bounds.contains(catcher.convert(point, from: nil))
        }
    }

    /// Chrome drawn above a panel whose clicks are its own, the search bar today. Weak, so a view that
    /// unmounts stops covering.
    private static let covers = NSHashTable<NSView>.weakObjects()

    static func trackCover(_ view: NSView, _ tracked: Bool) {
        if tracked { covers.add(view) } else { covers.remove(view) }
    }

    private static func chromeCovers(_ point: NSPoint, in window: NSWindow) -> Bool {
        covers.allObjects.contains { $0.window === window && $0.bounds.contains($0.convert(point, from: nil)) }
    }

    private static func panel(in window: NSWindow?, at point: NSPoint) -> HudLinkMarker.Marker? {
        guard let window, window.attachedSheet == nil, !askCovers(point, in: window),
              !chromeCovers(point, in: window) else { return nil }
        return panels.allObjects.first { panel in
            !panel.isHiddenOrHasHiddenAncestor && panel.window === window && panel.visibleRect.contains(panel.convert(point, from: nil))
        }
    }
}

/// Marks the bounds of chrome a HUD panel may lie under, so `HudLinkClick` leaves a command-click there to
/// that chrome. A background of the view it marks; it takes no hits itself.
struct HudClickCover: NSViewRepresentable {
    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            HudLinkClick.trackCover(self, window != nil)
        }
    }

    func makeNSView(context: Context) -> MarkerView { MarkerView() }
    func updateNSView(_ view: MarkerView, context: Context) {}
}
