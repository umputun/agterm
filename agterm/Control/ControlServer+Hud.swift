import AppKit
import CoreText
import Foundation
import os
import agtermCore

private let hudLogger = Logger(subsystem: "com.umputun.agterm", category: "ControlHud")

/// A session's live auto-hide timer and the revision that armed it. The revision is what makes a superseded
/// callback inert: an update restarts the interval without bumping `Session.overlaySlotGeneration`, which
/// would invalidate the caller's ownership of the panel.
struct HudAutoHide {
    let revision: Int
    /// When the panel comes down. A viewer's remaining lifetime is sampled from it, so a late subscriber
    /// gets what is left and not the configured interval again.
    let deadline: Date
    let task: Task<Void, Never>
}

/// Measures and publishes native HUDs. SwiftUI observes the spec stored on the session.
extension ControlServer {
    /// Arms `spec`'s auto-hide for `session`, replacing whatever was armed before, registers the
    /// cancellation the store calls from `discardHudBody`, and publishes the panel to attached viewers with
    /// the deadline it now has. A spec with no auto-hide only cancels, and still publishes.
    ///
    /// Called once the store accepts the change. A rejected open or update must leave the panel
    /// that is actually on screen with the deadline it actually has, and must not reach a viewer.
    func armHudAutoHide(_ session: Session, spec: HudSpec) {
        let id = session.id
        defer {
            library.store(forSession: id)?.publishHud(forSession: id, expiresAt: hudAutoHide[id]?.deadline,
                                                      now: hudClock())
        }
        let revision = (hudAutoHide[id]?.revision ?? 0) + 1
        hudAutoHide[id]?.task.cancel()
        hudAutoHide[id] = nil
        // clamped as well as validated: the conversion below traps on a large enough Double, and a raw-socket
        // caller reaching here past a validation that drifted must not take the app with it.
        let seconds = min(spec.effectiveHideAfter, HudSpec.maxHideAfter)
        guard seconds > 0 else { return }
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.hudAutoHide[id]?.revision == revision else { return }
            self.hudAutoHide[id] = nil
            // Close through the store so the deck and attached viewers see the change.
            self.library.store(forSession: id)?.closeHud(id)
        }
        hudAutoHide[id] = HudAutoHide(revision: revision, deadline: hudClock().addingTimeInterval(seconds),
                                      task: task)
        session.onHudDiscarded = { [weak self] in
            MainActor.assumeIsolated {
                self?.hudAutoHide[id]?.task.cancel()
                self?.hudAutoHide[id] = nil
            }
        }
    }

    func openHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        openHud(target, window: window, spec: spec, placement: ControlHudPlacement())
    }

    func openHud(_ target: String?, window: String?, spec: HudSpec,
                 placement: ControlHudPlacement) -> ControlResponse {
        openHud(target, window: window, spec: spec, placement: placement, fallbackToSession: false)
    }

    func openCommandFailureHud(_ target: String, spec: HudSpec, pane: OverlayPane?) -> ControlResponse {
        openHud(target, window: nil, spec: spec, placement: ControlHudPlacement(pane: pane), fallbackToSession: true)
    }

    /// A pane the origin placed its panel over may not be laid out here, so this falls back to session-wide.
    func openRemoteHud(_ target: String, spec: HudSpec, placement: ControlHudPlacement) -> ControlResponse {
        openHud(target, window: nil, spec: spec, placement: placement, fallbackToSession: true)
    }

    private func openHud(_ target: String?, window: String?, spec: HudSpec,
                         placement: ControlHudPlacement, fallbackToSession: Bool) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            guard let session = store.session(withID: id) else {
                return ControlResponse(ok: false, error: "no such session")
            }
            if session.overlayHidden { return ControlResponse(ok: false, error: OverlayVisibilityError.hidden) }
            let paneIdentity: UUID?
            let pane: OverlayPane?
            switch session.panePlacement(placement.pane, paneID: placement.paneID,
                                            requireVisible: true, invalidPaneError: "hud pane must be left or right") {
            case .resolved(let identity, let targetPane):
                paneIdentity = identity
                pane = targetPane
            case .rejected(let response):
                guard fallbackToSession else { return response }
                hudLogger.notice("failure panel for \"\(spec.message, privacy: .public)\" falling back to session-wide placement: \(response.error ?? "unknown placement error", privacy: .public)")
                paneIdentity = nil
                pane = nil
            }
            let fontSize = spec.fontSize ?? session.fontSize ?? GhosttyApp.shared.baseFontSize
            let (metrics, fontName) = self.hudMeasurement(for: session, pane: pane, fontSize: fontSize)
            guard store.openHud(id, spec: spec,
                                size: HudLayout.panelSize(for: spec, pane: metrics),
                                paneIdentity: paneIdentity, fontSize: fontSize) else {
                return ControlResponse(ok: false, error: "overlay already open")
            }
            self.watchHudGeometry(session)
            session.hudFontName = fontName
            self.armHudAutoHide(session, spec: spec)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func updateHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        updateHud(target, window: window, spec: spec, placement: ControlHudPlacement())
    }

    func updateHud(_ target: String?, window: String?, spec: HudSpec,
                   placement: ControlHudPlacement) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            // `hudActive` is the occupancy question, asked once and separately from the mutation below, so
            // a store that refused for another reason cannot come back as `noHud`.
            guard let session = store.session(withID: id), session.hudActive else {
                return ControlResponse(ok: false, error: OverlayHudError.noHud)
            }
            let paneIdentity: UUID?
            let pane: OverlayPane?
            switch session.panePlacement(placement.pane, paneID: placement.paneID,
                                            requireVisible: false, invalidPaneError: "hud pane must be left or right") {
            case .resolved(let identity, let targetPane):
                paneIdentity = identity
                pane = targetPane
            case .rejected(let response): return response
            }
            let (metrics, fontName) = self.hudMeasurement(for: session, pane: pane,
                                                         fontSize: self.liveHudFontSize(session))
            store.updateHud(id, spec: spec, size: HudLayout.panelSize(for: spec, pane: metrics),
                            paneIdentity: paneIdentity)
            session.hudFontName = fontName
            self.armHudAutoHide(session, spec: spec)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func closeHud(_ target: String?, window: String?) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            guard store.closeHud(id) else {
                return ControlResponse(ok: false, error: OverlayHudError.noHud)
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    /// Native panel insets, in points per side.
    static let windowPadding = (horizontal: 8.0, vertical: 6.0)

    /// watchHudGeometry coalesces deck size notifications into a single layout pass using the latest HUD state.
    func watchHudGeometry(_ session: Session) {
        let id = session.id
        session.onHudGeometryChange = { [weak self, weak session] in
            guard let self, self.hudGeometryPending.insert(id).inserted else { return }
            Task { @MainActor [weak self, weak session] in
                guard let self else { return }
                self.hudGeometryPending.remove(id)
                guard let session, session.hudActive else { return }
                self.refreshHud(session)
            }
        }
    }

    /// Remeasure without replacing the panel or restarting its expiry timer.
    func refreshHud(_ session: Session) {
        let (metrics, fontName) = hudMeasurement(for: session, pane: session.hudTargetPane,
                                                 fontSize: liveHudFontSize(session))
        session.hudFontName = fontName
        library.store(forSession: session.id)?.remeasureHud(session.id, pane: metrics)
    }

    func liveHudFontSize(_ session: Session) -> Double {
        session.hudFontSize ?? session.fontSize ?? GhosttyApp.shared.baseFontSize
    }

    func hudMeasurement(for session: Session, pane: OverlayPane? = nil,
                        fontSize: Double) -> (metrics: PaneMetrics, fontName: String?) {
        let surface = pane == .right ? session.splitSurface : session.surface
        let fontName = (surface as? GhosttySurfaceView)?.primaryFontName ?? settingsModel.settings.fontFamily
        let cell = Self.cellSize(family: fontName, size: fontSize)
        let size: (width: Double, height: Double)
        if let pane, let frame = session.hudPaneFrames[pane] {
            size = (frame.width, frame.height)
        } else if let pane {
            if let view = surface as? GhosttySurfaceView,
               view.window != nil, !view.suppressFocusChange {
                let frame = view.convert(view.bounds, to: nil)
                size = (frame.width, frame.height)
            } else {
                size = (0, 0)
            }
        } else if let detail = session.hudPaneFrames.detail {
            size = (detail.width, detail.height)
        } else {
            let frames = [session.surface, session.splitSurface]
                .compactMap { $0 as? GhosttySurfaceView }
                .filter { $0.window != nil }
                .map { $0.convert($0.bounds, to: nil) }
            let area = frames.dropFirst().reduce(frames.first ?? .zero) { $0.union($1) }
            size = (area.width, area.height)
        }
        let metrics = PaneMetrics(cellWidth: cell.width, cellHeight: cell.height,
                                  paneWidth: size.width, paneHeight: size.height,
                                  paddingWidth: Self.windowPadding.horizontal,
                                  paddingHeight: Self.windowPadding.vertical)
        return (metrics, fontName)
    }

    static func hudFont(family: String?, size: Double) -> NSFont {
        family.flatMap { NSFont(name: $0, size: size) } ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// One cell of `family` at `size`: the horizontal advance of a digit (every glyph advances the same in
    /// a monospaced face) and ascent + descent + leading for the line box. An unresolvable family falls
    /// back to the system monospaced face rather than to a guessed ratio.
    static func cellSize(family: String?, size: Double) -> (width: Double, height: Double) {
        let font = hudFont(family: family, size: size)
        var characters: [UniChar] = Array("0".utf16)
        var glyph = CGGlyph()
        var advance = CGSize.zero
        if CTFontGetGlyphsForCharacters(font, &characters, &glyph, 1) {
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        } else {
            // a face with no glyph for "0" would otherwise leave the advance at zero and drive every panel to
            // the clamp's floor with nothing to explain it
            NSLog("hud: no digit glyph in %@, falling back to a one-point cell", font.fontName)
        }
        let height = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        return (width: max(advance.width, 1), height: max(height, 1))
    }
}
