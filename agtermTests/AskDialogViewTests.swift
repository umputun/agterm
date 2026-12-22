import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AskDialogViewTests: XCTestCase {
    func testSessionAskAnswerDoesNotTakeFocusFromAnUncoveredPane() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        try fixture.open(pane: .right)
        fixture.mount()
        let catcher = try XCTUnwrap(fixture.catcher)
        let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 100, height: 24))
        fixture.window.contentView?.addSubview(field)
        fixture.window.makeFirstResponder(field)
        let responder = fixture.window.firstResponder
        let ask = try XCTUnwrap(fixture.session.askPending)
        fixture.session.resolveAsk(id: ask.id, ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        catcher.updateFocus(revision: 1)
        XCTAssertTrue(fixture.window.firstResponder === responder)
        XCTAssertEqual(AskRegistry.shared.result(for: ask.id)?.result.result, .answered)
    }

    func testADropOnAPaneAskNeverReachesThePaneOrPageBehindIt() throws {
        let fix = try SessionAskTestFixture()
        defer { fix.close() }
        try fix.open(pane: .left)
        fix.mount()
        let content = try XCTUnwrap(fix.window.contentView)
        let page = HtmlOverlayWebView(frame: content.bounds, configuration: WKWebViewConfiguration())
        content.addSubview(page)
        let terminal = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        let text = testPasteboard { $0.setString("words", forType: .string) }
        let onAsk = FakeDrag(text, over: content, at: NSPoint(x: 100, y: 150))
        let beside = FakeDrag(text, over: content, at: NSPoint(x: 450, y: 150))

        for view in [page, terminal] as [NSView] {
            XCTAssertNotEqual(view.draggingEntered(beside), [], "\(type(of: view))")
            XCTAssertEqual(view.draggingUpdated(onAsk), [], "\(type(of: view))")
            XCTAssertFalse(view.performDragOperation(onAsk), "\(type(of: view))")
            XCTAssertEqual(view.draggingEntered(onAsk), [], "\(type(of: view))")
            XCTAssertNotEqual(view.draggingUpdated(beside), [], "\(type(of: view))")
        }
    }

    func testLettersInTheOtherFieldNeverFireButtonHotkeys() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        let ask = PendingAsk(id: UUID().uuidString, title: "Pick", buttons: [ControlAskButton(id: "go", label: "Go", hotkey: "g")],
                             form: otherChoices(multiple: true))
        XCTAssertTrue(fixture.session.openAsk(ask))
        XCTAssertTrue(AskRegistry.shared.register(id: ask.id, owner: .session(fixture.session.id, window: fixture.windowID)))
        fixture.mount()
        let editor = try otherEditor(in: fixture)
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.setSelectedRange(NSRange(location: 1, length: 0))
        editor.keyDown(with: try event(5, text: "g"))
        XCTAssertNotNil(fixture.session.askPending)
        XCTAssertEqual(editor.string, "xg")
        XCTAssertEqual(fixture.session.askDraft?.text, "xg")
    }

    private func otherChoices(multiple: Bool) -> AskForm {
        .choices(AskChoiceForm(choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")],
                               multiple: multiple, other: "Something else"))
    }

    /// Moves the cursor onto the free-form row through the session draft and returns its focused field editor.
    private func otherEditor(in fixture: SessionAskTestFixture) throws -> NSTextView {
        let askID = try XCTUnwrap(fixture.session.askPending?.id)
        fixture.session.updateAskDraft(id: askID) { $0.moveCursor(by: 10) }
        XCTAssertTrue(waitUntil { fixture.window.firstResponder is AskFieldEditor },
                      "responder \(String(describing: fixture.window.firstResponder))")
        return try XCTUnwrap(fixture.window.firstResponder as? NSTextView)
    }

    func testTheDraftSurvivesTheDialogUnmountingAndComingBack() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        try fixture.open(form: .input(AskInputForm(mode: .line)))
        fixture.mount()
        let editor = try XCTUnwrap(fixture.window.firstResponder as? NSTextView)
        editor.insertText("kept", replacementRange: NSRange(location: NSNotFound, length: 0))
        fixture.window.contentView = nil
        fixture.mount()
        let remounted = try XCTUnwrap(fixture.window.firstResponder as? NSTextView)
        XCTAssertEqual(remounted.string, "kept")
    }

    func testAnInsertNamingOneAskNeverReachesAnotherAsksEditor() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        try fixture.open(form: .input(AskInputForm(mode: .line)))
        fixture.mount()
        let editor = try XCTUnwrap(fixture.window.firstResponder as? NSTextView)
        let pick = PickController()
        PickRegistry.shared.register(fixture.windowID, controller: pick)
        let unmounted = PendingAsk(id: UUID().uuidString, title: "Other", buttons: [ControlAskButton(id: "ok", label: "OK")],
                                   form: .input(AskInputForm(mode: .line)))
        XCTAssertTrue(pick.openAsk(unmounted))

        let refused = ControlServer.insertIntoAsk(unmounted.id, store: fixture.store, window: fixture.window,
                                                  windowID: fixture.windowID, text: "dictated")
        XCTAssertEqual(refused.error, InsertRefusal.noFocus)
        XCTAssertEqual(editor.string, "")
        XCTAssertEqual(fixture.session.askDraft?.text ?? "", "")
        XCTAssertEqual(pick.askDraft?.text ?? "", "")
        pick.cancelAsk()

        let shown = try XCTUnwrap(fixture.session.askPending?.id)
        let inserted = ControlServer.insertIntoAsk(shown, store: fixture.store, window: fixture.window,
                                                   windowID: fixture.windowID, text: "dictated")
        XCTAssertTrue(inserted.ok, inserted.error ?? "")
        XCTAssertEqual(editor.string, "dictated")
        XCTAssertEqual(fixture.session.askDraft?.text, "dictated")
    }

    func testHotkeysFoldCaseAndIgnoreCommandControlOrOption() throws {
        XCTAssertEqual(AskKeyCatcher.key(for: try event(0, text: "A", modifiers: .shift)), .hotkey("a"))
        XCTAssertEqual(AskKeyCatcher.key(for: try event(0, text: "a")), .hotkey("a"))
        for modifiers: NSEvent.ModifierFlags in [.command, .control, .option, [.shift, .command]] {
            XCTAssertNil(AskKeyCatcher.key(for: try event(0, text: "a", modifiers: modifiers)))
            XCTAssertNil(AskKeyCatcher.key(for: try event(36, modifiers: modifiers)))
        }
    }

    private func event(_ keyCode: UInt16, text: String = "", modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                                      isARepeat: false, keyCode: keyCode))
    }

    /// Pumps the main run loop in short slices until `condition` holds or `timeout` passes; a focus handover or a
    /// scroll position lands a run-loop turn after layout, and a slow machine can take longer than a fixed pump.
    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while !condition() {
            guard Date() < deadline else { return false }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        return true
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func descendant<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews {
            if let match = descendant(type, in: child) { return match }
        }
        return nil
    }
}

@MainActor
final class SessionAskTestFixture {
    let library: WindowLibrary
    let store: AppStore
    let actions: AppActions
    let session: Session
    let windowID: UUID
    let window: SessionAskTestWindow
    private let directory: URL
    private let previousResolver: (AskRegistry.Owner) -> PendingAsk?

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ask-focus-\(UUID().uuidString)")
        library = WindowLibrary(directory: directory)
        store = try XCTUnwrap(library.activeStore)
        session = try XCTUnwrap(store.activeSession)
        windowID = try XCTUnwrap(library.activeWindowID)
        actions = AppActions(library: library)
        session.hasSplit = true
        session.isSplit = true
        session.splitPaneIdentity = UUID()
        window = SessionAskTestWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 300),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(windowID, window: window)
        previousResolver = AskRegistry.shared.resolveOwner
        let store = store, previous = previousResolver
        AskRegistry.shared.resolveOwner = { owner in
            if case .session(let id, _) = owner, let session = store.session(withID: id) { return session.askPending }
            return previous(owner)
        }
    }

    var catcher: AskKeyCatcher.KeyCatcherView? {
        AskKeyCatcher.KeyCatcherView.sessionCatchers.object(forKey: session.id as NSUUID)
    }

    func open(pane: OverlayPane? = nil, form: AskForm? = nil) throws {
        let buttons = form == nil ? [ControlAskButton(id: "yes", label: "Yes")]
            : [ControlAskButton(id: "ok", label: "OK"), ControlAskButton(id: "cancel", label: "Cancel")]
        let ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: buttons, defaultID: form == nil ? nil : "ok",
                             form: form, cancelID: form == nil ? nil : "cancel")
        let identity = pane.map { $0 == .left ? session.paneIdentity : session.splitPaneIdentity! }
        XCTAssertTrue(session.openAsk(ask, paneIdentity: identity))
        XCTAssertTrue(AskRegistry.shared.register(id: ask.id, owner: .session(session.id, window: windowID)))
    }

    func overlay(frames: HudPaneFrames? = nil, detail: CGRect = CGRect(x: 0, y: 0, width: 600, height: 300)) -> SessionAskOverlay {
        SessionAskOverlay(session: session, store: store, actions: actions, windowID: windowID,
                          detailFrame: detail,
                          paneFrames: frames ?? HudPaneFrames(left: HudPaneFrame(x: 0, y: 0, width: 300, height: 300),
                                                             right: HudPaneFrame(x: 300, y: 0, width: 300, height: 300)),
                          font: .monospacedSystemFont(ofSize: 13, weight: .regular), foreground: .white, background: .black)
    }

    func mount(frames: HudPaneFrames? = nil) {
        let host = NSHostingView(rootView: overlay(frames: frames).frame(width: 600, height: 300))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        catcher?.updateFocus(revision: 1)
    }

    func close() {
        session.cancelPendingAsk()
        catcher?.unregister()
        AskRegistry.shared.resolveOwner = previousResolver
        PickRegistry.shared.unregister(windowID)
        TerminalZoomRegistry.shared.unregister(windowID)
        DashboardControllerRegistry.shared.unregister(windowID)
        WindowRegistry.shared.unregister(windowID)
        window.contentView = nil
        window.orderOut(nil)
        try? FileManager.default.removeItem(at: directory)
    }
}

/// Key eligibility is controlled here; the isolated Debug check verifies real window activation.
final class SessionAskTestWindow: NSWindow {
    var keyEligible = true
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { keyEligible }
}
