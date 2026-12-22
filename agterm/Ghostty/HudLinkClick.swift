import AppKit
import SwiftUI
import agtermCore

/// The marker takes no hits. The local monitor handles only link chords, leaving input with the pane.
struct HudLinkMarker: NSViewRepresentable {
    let model: LinkHoverModel
    /// A nil target marks the whole panel, including unlinked text and padding.
    let target: HudLinkClick.Target?

    final class Marker: NSView {
        weak var model: LinkHoverModel?
        var target: HudLinkClick.Target?
        func showLabel() {
            if let target, target.preview {
                model?.label = LinkHover.label(for: target.raw) { _ in nil }
            } else {
                model?.label = nil
            }
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            HudLinkClick.scheduleHoverRefresh()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            HudLinkClick.scheduleHoverRefresh()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            HudLinkClick.track(self, window != nil)
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.model = model
        view.target = target
        // Ancestors can move a segment even when its own frame and destination are unchanged.
        HudLinkClick.scheduleHoverRefresh()
    }
}

@MainActor
enum HudLinkClick {
    struct Settings: Equatable {
        var detected = true
        var explicit = true
        var previews = "true"

        func target(for run: HudMarkdown.Run) -> Target? {
            guard let raw = run.link else { return nil }
            let automatic = run.style.contains(.detectedLink)
            guard automatic ? detected : explicit else { return nil }
            return Target(raw: raw, source: automatic ? .detected : .osc8,
                          preview: previews == "true" || (previews == "osc8" && !automatic))
        }
    }

    struct Target: Equatable {
        let raw: String
        let source: LinkPolicy.ClickSource
        let preview: Bool
    }

    struct Segment {
        var runs: [HudMarkdown.Run]
        let target: Target?
    }

    /// Keep a Markdown label's destination even when its visible text looks like another URL.
    static func segments(_ row: [HudMarkdown.Run], settings: Settings) -> [Segment] {
        var parts: [Segment] = []
        for run in row {
            let target = settings.target(for: run)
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
    private static var claimedPress = false
    private static weak var pointerWindow: NSWindow?
    private static var pointer = NSPoint.zero
    private static var refreshPending = false
    private(set) static weak var hovered: HudLinkMarker.Marker?
    static var ownsCursor: Bool { hovered != nil }

    /// A panel freed while tracked leaves the monitor installed, which costs nothing: `panels` is weak.
    static func track(_ panel: HudLinkMarker.Marker, _ tracked: Bool) {
        scheduleHoverRefresh()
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
        pointerWindow = isLinkChord(event.modifierFlags) && event.type != .mouseExited ? event.window : nil
        if let point { pointer = point }
        refreshHover()
    }

    /// Re-hit-test after layout, including when a different link slides under a stationary pointer.
    static func scheduleHoverRefresh() {
        guard pointerWindow != nil, !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async {
            refreshPending = false
            refreshHover()
        }
    }

    private static func refreshHover() {
        let marker = panel(in: pointerWindow, at: pointer)
        let owned = ownsCursor
        if hovered !== marker { hovered?.model?.label = nil }
        hovered = marker
        marker?.showLabel()
        guard owned || ownsCursor else { return }
        DispatchQueue.main.async {
            if hovered?.target != nil { NSCursor.pointingHand.set() } else if owned || ownsCursor { NSCursor.iBeam.set() }
        }
    }

    static func consumes(_ event: NSEvent) -> Bool {
        if event.type == .leftMouseUp {
            guard claimedPress else { return false }
            defer { claimedPress = false; pressed = nil; pressedTarget = nil }
            guard let target = pressedTarget, let pressed, pressed.target == target, isLinkChord(event.modifierFlags),
                  panel(in: event.window, at: event.locationInWindow) === pressed else { return true }
            let intent: LinkPolicy.ClickIntent = event.modifierFlags.contains(.option) ? .reveal : .normal
            LinkOpener.shared.follow(target.raw, from: .hud, pane: nil, cwd: nil,
                                     gesture: .init(intent: intent, source: target.source))
            return true
        }
        guard event.type == .leftMouseDown, isLinkChord(event.modifierFlags),
              let marker = panel(in: event.window, at: event.locationInWindow) else { return false }
        claimedPress = true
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

    /// covers is the chrome drawn above a panel, a pane or a page whose clicks and drops are its own.
    /// Weak, so a view that unmounts stops covering.
    private static let covers = NSHashTable<NSView>.weakObjects()

    static func trackCover(_ view: NSView, _ tracked: Bool) {
        if tracked { covers.add(view) } else { covers.remove(view) }
        scheduleHoverRefresh()
    }

    private static func chromeCovers(_ point: NSPoint, in window: NSWindow) -> Bool {
        covers.allObjects.contains { $0.window === window && $0.bounds.contains($0.convert(point, from: nil)) }
    }

    /// covered says whether an ask or a `HudClickCover` is drawn over a point of the window.
    static func covered(_ point: NSPoint, in window: NSWindow) -> Bool {
        askCovers(point, in: window) || chromeCovers(point, in: window)
    }

    private static func panel(in window: NSWindow?, at point: NSPoint) -> HudLinkMarker.Marker? {
        guard let window, window.attachedSheet == nil, !covered(point, in: window) else { return nil }
        var background: HudLinkMarker.Marker?
        for marker in panels.allObjects where marker.window === window && !marker.isHiddenOrHasHiddenAncestor {
            // SwiftUI hosts can leave clipsToBounds off. AppKit's visibleRect can then include
            // the entire panel even for a marker only as wide as one word.
            let local = marker.convert(point, from: nil)
            guard marker.bounds.contains(local), marker.visibleRect.contains(local) else { continue }
            if marker.target != nil { return marker }
            background = marker
        }
        return background
    }
}

@MainActor
extension NSDraggingInfo {
    /// isCovered says SwiftUI chrome is drawn where the drag is, which AppKit's drag lookup does not see. A view
    /// refuses such a drag itself: unregistering would hand it to the view behind.
    var isCovered: Bool {
        draggingDestinationWindow.map { HudLinkClick.covered(draggingLocation, in: $0) } ?? false
    }
}

/// HudClickCover marks chrome that blocks drops and HUD link clicks without taking hits itself. It goes in the
/// background of the view it marks.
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
