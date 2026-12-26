import Foundation
import Testing
import UIKit.UIGestureRecognizerSubclass
import WebKit
@testable import agterm

@MainActor
struct TerminalViewTests {
    @Test(arguments: ["typing", "touch", "cover", "ctrl", "route"])
    func anyInputOrACoverEndsAGlideOnTheArrowRouteWithNoArrowAfterIt(brake: String) {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var arrows: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { arrows.append($0) })
        screen.feed(Data("\u{1b}[?1049h\u{1b}[?1007h".utf8))
        let host = TerminalHost()
        host.attach(screen)
        host.canvas.terminal = screen.terminal

        host.glide(velocity: 2000, at: TerminalSelection.Point(x: 0, y: 0))
        host.tick(0.05)
        let sent = arrows.count
        #expect(sent > 0)

        switch brake {
        case "typing": screen.input.key(.enter)
        case "touch": host.touchesBegan([], with: nil)
        case "ctrl": screen.input.ctrlLatched = true
        case "route": screen.feed(Data("\u{1b}[?1000h".utf8))
        default: host.covered = true
        }
        host.tick(0.05)
        #expect(arrows.count == sent)
    }

    @Test func aCoveredTerminalTakesNoKeysUntilTheCoverLifts() {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var typed: [Data] = []
        screen.openInput(typed: { typed.append($0) }, gesture: { _ in })
        let host = TerminalHost()
        host.attach(screen)

        host.covered = true
        let backspace = { host.keys.textView(host.keys, shouldChangeTextIn: NSRange(location: 0, length: 1), replacementText: "") }
        _ = backspace()
        #expect(typed.isEmpty)

        host.covered = false
        _ = backspace()
        #expect(typed == [Data([0x7f])])
    }

    @Test func dictationReachesThePaneOnceAndNeverAsAReturn() {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var typed: [Data] = []
        screen.openInput(typed: { typed.append($0) }, gesture: { _ in })
        let host = TerminalHost()
        host.attach(screen)

        host.keys.insertText("rm")
        #expect(typed.isEmpty)

        host.keys.insertDictationResult([Phrase("rm it\n"), Phrase("now\n")])
        host.keys.insertDictationResult([Phrase("\n")])
        #expect(typed == [Data("rm it now".utf8)])
    }

    @Test func aWholeRowGlideAtTheEndOfHistoryLeavesTheNextTapToTheTerminal() throws {
        let defaults = try #require(UserDefaults(suiteName: "smooth-\(UUID().uuidString)"))
        defaults.set(false, forKey: SmoothScroll.key)
        let screen = TerminalScreen(cols: 20, rows: 5)
        let host = TerminalHost(defaults: defaults)
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        var taps = 0
        host.tapped = { taps += 1 }

        host.glide(velocity: -2000, at: TerminalSelection.Point(x: 0, y: 0))
        host.tick(0.05)
        host.touchesBegan([], with: nil)
        host.tap()
        #expect(taps == 1)
    }

    @Test(arguments: [false, true])
    func aFlickRerouteNearItsLiftSendsNoArrows(movedAfter: Bool) {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var arrows: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { arrows.append($0) })
        let host = TerminalHost()
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        let pan = FixedPan()
        host.addGestureRecognizer(pan)

        pan.state = .began
        host.scrolled(pan)
        screen.feed(Data("\u{1b}[?1049h\u{1b}[?1007h".utf8))
        if movedAfter {
            pan.state = .changed
            host.scrolled(pan)
        }
        pan.state = .ended
        host.scrolled(pan)
        host.tick(0.05)
        #expect(arrows.isEmpty)
    }

    @Test(arguments: ["\u{1b}[?1007h", "\u{1b}[?1000h\u{1b}[?1006h"])
    func aDragThatSawInputClosedSendsNothingOnceItOpensAndTheNextDragDoes(mode: String) {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var arrows: [Data] = []
        screen.feed(Data("\u{1b}[?1049h\(mode)".utf8))
        let host = TerminalHost()
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        func openInput() { screen.openInput(typed: { _ in }, gesture: { arrows.append($0) }) }
        func drag(openBeforeMoving: Bool = false, otherTouch: UITouch? = nil, _ meanwhile: () -> Void) {
            let pan = FixedPan()
            host.addGestureRecognizer(pan)
            let touch = FixedTouch(x: 50, hitView: host.canvas)
            let event = otherTouch.map { TouchEvent([touch, $0]) }
            host.touchesBegan([touch], with: event)
            if openBeforeMoving { openInput() }
            pan.state = .began
            host.scrolled(pan)
            meanwhile()
            for (state, y) in [(UIGestureRecognizer.State.changed, 100.0), (.ended, 200.0)] {
                pan.moved = CGPoint(x: 0, y: y)
                pan.speed = CGPoint(x: 0, y: 2000)
                pan.state = state
                host.scrolled(pan)
            }
            host.tick(0.05)
        }

        drag(openBeforeMoving: true) {}
        #expect(arrows.isEmpty)

        screen.closeInput()
        drag { openInput() }
        #expect(arrows.isEmpty)

        drag {
            screen.closeInput()
            openInput()
        }
        #expect(arrows.isEmpty)

        let keys = UIView()
        let heldKey = FixedTouch(x: 10, hitView: keys)
        drag(otherTouch: heldKey) {}
        #expect(!arrows.isEmpty)
    }

    @Test func changingTerminalsCancelsTheDragEvenWhenBothCanScroll() async throws {
        let screen = TerminalScreen(cols: 20, rows: 5)
        let host = TerminalHost()
        host.attach(screen)
        host.display(screen.terminal)
        let rows = Data((1...20).map { "\r\nline \($0)" }.joined().utf8)
        screen.feed(rows)
        let pan = FixedPan(target: host, action: #selector(TerminalHost.scrolled(_:)))
        host.addGestureRecognizer(pan)
        host.touchesBegan([], with: nil)
        pan.state = .began
        #expect(pan.state == .began)
        pan.moved = CGPoint(x: 0, y: 2 * host.canvas.cell.height)
        pan.state = .changed
        try #require(await eventually { screen.terminal.history.below })
        screen.reset(cols: 20, rows: 5)
        screen.feed(rows)
        let bottom = screen.terminal.frame()
        host.display(screen.terminal)
        #expect(pan.state == .cancelled || pan.state == .possible)
        try #require(await eventually { pan.state == .possible })
        #expect(pan.isEnabled)
        host.tick(0.05)
        #expect(screen.terminal.frame().cells == bottom.cells)
    }

    @Test func aPinchCannotResizeAnAttachThatHasOnlyReportedItsRole() async throws {
        let harness = PaneSessionTests.Harness()
        await harness.live()
        let screen = harness.pane.screen
        let defaults = try #require(UserDefaults(suiteName: "pinch-\(UUID().uuidString)"))
        let host = TerminalHost(defaults: defaults)
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 300)
        host.attach(screen)
        host.display(screen.terminal)
        host.layoutIfNeeded()
        host.grid = { harness.pane.grid(cols: $0, rows: $1) }
        host.zoomable = { harness.pane.resizable }
        let start = host.canvas.size
        func begin(touch: Bool = true) -> UIPinchGestureRecognizer {
            let pinch = UIPinchGestureRecognizer()
            host.addGestureRecognizer(pinch)
            if touch { host.touchesBegan([], with: nil) }
            pinch.state = .began
            host.pinched(pinch)
            return pinch
        }
        func enlarge(_ pinch: UIPinchGestureRecognizer) {
            pinch.state = .changed
            pinch.scale = 1.5
            host.pinched(pinch)
            pinch.state = .ended
            host.pinched(pinch)
        }
        let first = begin()
        harness.attach.end(.lost("reset"))
        harness.pane.grid(cols: 60, rows: 18)
        harness.attach.role("leader", 2)
        #expect(!screen.open)
        #expect(!harness.pane.resizable)
        enlarge(first)
        enlarge(begin())
        let last = begin()
        harness.attach.print("$ ")
        #expect(screen.open)
        enlarge(last)
        #expect(host.canvas.size == start)
        #expect(harness.attach.resizes.isEmpty)
        host.display(screen.terminal)
        enlarge(begin(touch: false))
        #expect(host.canvas.size > start)
        #expect(!harness.attach.resizes.isEmpty)
    }

    @Test func aLivePinchContinuesAcrossAcknowledgementsAndKeepsItsSizeOnDrop() async throws {
        let harness = PaneSessionTests.Harness()
        harness.holdPresence = true
        await harness.live()
        let screen = harness.pane.screen
        let defaults = try #require(UserDefaults(suiteName: "live-pinch-\(UUID().uuidString)"))
        let host = TerminalHost(defaults: defaults)
        host.attach(screen)
        host.display(screen.terminal)
        host.zoomable = { harness.pane.resizable }
        #expect(!screen.open)
        let pinch = UIPinchGestureRecognizer()
        host.addGestureRecognizer(pinch)
        host.touchesBegan([], with: nil)
        pinch.state = .began
        host.pinched(pinch)
        pinch.state = .changed
        pinch.scale = 1.5
        host.pinched(pinch)
        #expect(host.canvas.size > TerminalFontSize.standard)
        let before = host.canvas.size
        harness.acknowledge?(true)
        #expect(screen.open)
        harness.acknowledge?(false)
        #expect(!screen.open)
        pinch.scale = 1.8
        host.pinched(pinch)
        #expect(host.canvas.size > before)
        harness.attach.end(.lost("reset"))
        #expect(TerminalHost(defaults: defaults).canvas.size == host.canvas.size)
    }

    @Test func aDragBegunOverASelectionSendsNoArrowsWhenOutputEndsTheSelection() {
        let screen = TerminalScreen(cols: 20, rows: 5)
        var arrows: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { arrows.append($0) })
        screen.feed(Data("\u{1b}[?1049h\u{1b}[?1007hword".utf8))
        let host = TerminalHost()
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        host.layoutIfNeeded()
        host.canvas.select(screen.terminal.word(at: .init(x: 1, y: 0)))
        let pan = FixedPan()
        host.addGestureRecognizer(pan)

        pan.state = .began
        host.scrolled(pan)
        screen.feed(Data("\u{1b}[2J".utf8))
        #expect(host.canvas.current() == nil)
        pan.moved = CGPoint(x: 0, y: 100)
        for state in [UIGestureRecognizer.State.changed, .ended] {
            pan.state = state
            host.scrolled(pan)
        }
        host.tick(0.05)
        #expect(arrows.isEmpty)
    }

    @Test func aLinkActionUsesTheAddressOutputChangedWhileItsMenuWasOpen() throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let screen = TerminalScreen(cols: 40, rows: 5)
        screen.feed(Data("https://example.org/old".utf8))
        let host = TerminalHost(pasteboard: pasteboard)
        var opened: [URL] = []
        host.openLink = { opened.append($0) }
        host.frame = CGRect(x: 0, y: 0, width: 640, height: 200)
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        host.layoutIfNeeded()
        let part = TerminalSelection(anchor: .init(x: 8, y: 0), end: .init(x: 14, y: 0))

        for title in ["Copy Link", "Open Link"] {
            screen.feed(Data("\u{1b}[1;21Hold".utf8))
            host.canvas.select(part)
            let menu = host.editMenuInteraction(UIEditMenuInteraction(delegate: host), menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero),
                                                suggestedActions: [])
            let action = try #require(menu?.children.first { $0.title == title } as? UIAction)
            screen.feed(Data("\u{1b}[1;21Hnew".utf8))
            #expect(host.canvas.current() == part)
            action.performWithSender(nil, target: nil)
        }
        #expect(pasteboard.string == "https://example.org/new")
        #expect(opened.map(\.absoluteString) == ["https://example.org/new"])
    }

    @Test func copyingAsParagraphsJoinsHighlightedLinesAndRemovesEveryIndent() throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let screen = TerminalScreen(cols: 20, rows: 8)
        screen.feed(Data("  The first part\r\n  goes  on\r\n\r\n    alone\r\n\r\n  abcdefghijklmnopqrstuvwx\r\n  ends é漢".utf8))
        let host = TerminalHost(pasteboard: pasteboard)
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        host.layoutIfNeeded()
        let all = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 19, y: 7))

        func action(_ title: String) throws -> UIAction {
            host.canvas.select(all)
            let menu = host.editMenuInteraction(UIEditMenuInteraction(delegate: host), menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero),
                                                suggestedActions: [])
            return try #require(menu?.children.first { $0.title == title } as? UIAction)
        }

        try action("Copy").performWithSender(nil, target: nil)
        #expect(pasteboard.string == "  The first part\n  goes  on\n\n    alone\n\n  abcdefghijklmnopqrstuvwx\n  ends é漢")

        let paragraph = try action("Copy as Paragraph")
        screen.feed(Data("\u{1b}[1;3HNew".utf8))
        paragraph.performWithSender(nil, target: nil)
        #expect(pasteboard.string == "The first part goes  on\n\nalone\n\nabcdefghijklmnopqrstuvwx ends é漢")

        pasteboard.string = "kept"
        paragraph.performWithSender(nil, target: nil)
        #expect(pasteboard.string == "kept")
        #expect(TerminalSelection.paragraphs(from: "  one\n\n  two") == nil)
        #expect(TerminalSelection.paragraphs(from: "甲\n\u{3000}\n乙") == nil)
        #expect(TerminalSelection.paragraphs(from: "\u{3000}甲\n\u{3000}乙\n\u{3000}\n  Ship it.") == "甲 乙\n\nShip it.")
    }

    // a real pan reports zero translation at .began, which read every sideways start as vertical
    @Test(arguments: [("kept", -200.0, 0.0, 10.0, 0), ("kept split", -10.0, -3000.0, 10.0, 0), ("kept split", -100.0, -3000.0, 10.0, 1),
                      ("kept split", -100.0, -3000.0, 600.0, 0), ("fitted split", -100.0, 0.0, 10.0, 0), ("fitted split", -100.0, -3000.0, 10.0, 1),
                      ("fitted split", 260.0, 0.0, 10.0, -1)])
    func aSidewaysDragPansAKeptGridToItsEdgeAndOnlyThenTurnsToTheSplitPaneBesideIt(setup: String, past: Double, flick: Double, rise: Double, step: Int) {
        let kept = setup.hasPrefix("kept")
        let screen = TerminalScreen(cols: 200, rows: 5)
        var arrows: [Data] = []
        screen.openInput(typed: { _ in }, gesture: { arrows.append($0) })
        screen.feed(Data("\u{1b}[?1049h\u{1b}[?1007h".utf8))
        let host = TerminalHost()
        host.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        host.attach(screen)
        host.canvas.terminal = screen.terminal
        if kept { host.fixed = KeptGrid(grid: PtyGrid(cols: 200, rows: 5), pane: UUID()) }
        var turned: [Int] = []
        if setup.hasSuffix("split") { host.switchPane = { turned.append($0) } }
        let pan = FixedPan()
        host.addGestureRecognizer(pan)
        let edge = kept ? 200 * host.canvas.cell.width - (320 - 2 * TerminalHost.margin) : 0
        let travel = CGFloat(past) - (past < 0 ? edge : 0)

        let steps: [(UIGestureRecognizer.State, CGPoint, CGPoint)] = [(.began, .zero, CGPoint(x: past < 0 ? -900 : 900, y: rise)),
                                                                     (.changed, CGPoint(x: travel, y: -60), CGPoint(x: 0, y: 2000)),
                                                                     (.ended, .zero, CGPoint(x: flick, y: 2000))]
        for (state, moved, speed) in steps {
            pan.moved = moved
            pan.speed = speed
            pan.state = state
            host.scrolled(pan)
        }
        host.tick(0.05)
        #expect(arrows.isEmpty)
        #expect(turned == (step == 0 ? [] : [step]))
        #expect(host.canvas.origin.x == (past < 0 ? edge : 0))
    }

    // a swipe over a page went to iOS's Back, and one that takes every drag would leave a wide table unscrollable
    @Test(arguments: [(0.0, -1.0, true), (0.0, 1.0, false), (150.0, 1.0, true), (300.0, -1.0, false)])
    func aWideTableInAPageKeepsADragOnlyWhileItHasMoreToShow(offset: Double, dx: Double, scrolls: Bool) {
        let page = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        let table = UIScrollView(frame: CGRect(x: 10, y: 10, width: 300, height: 80))
        table.contentSize = CGSize(width: 600, height: 80)
        table.contentOffset.x = offset
        page.addSubview(table)

        #expect(PageSwipe.scrolls(page, at: CGPoint(x: 50, y: 50), by: dx) == scrolls)
        #expect(!PageSwipe.scrolls(page, at: CGPoint(x: 50, y: 300), by: dx))
    }

    // a slow drag of a selection handle that waited for the swipe switched panes instead
    @Test func aPagesScrollingAndBackWaitForTheSwipeButItsSelectionHandlesDoNot() {
        let screen = UIView(), page = UIView(), scroll = UIScrollView(), handle = UIView()
        screen.addSubview(page)
        page.addSubview(scroll)
        scroll.addSubview(handle)
        let swipe = PageSwipe { _, _ in }
        swipe.attach(to: page)
        let pan = page.gestureRecognizers![0]
        func waits(_ view: UIView, _ other: UIGestureRecognizer = UIPanGestureRecognizer()) -> Bool {
            view.addGestureRecognizer(other)
            return swipe.gestureRecognizer(pan, shouldBeRequiredToFailBy: other)
        }

        #expect(waits(screen))
        #expect(waits(scroll))
        #expect(!waits(handle))
        #expect(!waits(screen, UIScreenEdgePanGestureRecognizer()))
    }

    // iOS's Back left off after a touch takes the swipe out of every screen of the app
    @Test func aTouchHoldsBackOnlyWhileItCanGoBackInThePage() async throws {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 400))
        let controller = UIViewController()
        controller.view.addSubview(web)
        let navigation = UINavigationController(rootViewController: controller)
        var back = [try #require(navigation.interactivePopGestureRecognizer)]
        if #available(iOS 26.0, *) { back.append(try #require(navigation.interactiveContentPopGestureRecognizer)) }
        let swipe = PageSwipe { _, _ in }
        swipe.web = web
        swipe.attach(to: web)
        let pan = try #require(web.gestureRecognizers?.first { $0.delegate === swipe })
        let drag = FixedPan()
        web.addGestureRecognizer(drag)
        func takes(_ x: CGFloat) -> [Bool] {
            _ = swipe.gestureRecognizer(pan, shouldReceive: FixedTouch(x: x))
            let held = back.map { !$0.isEnabled }
            let begins = [900.0, -900.0].map { speed in
                drag.speed = CGPoint(x: speed, y: 0)
                return swipe.gestureRecognizerShouldBegin(drag)
            }
            pan.reset()
            #expect(back.map(\.isEnabled) == back.map { _ in true })
            return held + begins
        }
        let free = back.map { _ in false }, held = back.map { _ in true }

        #expect(takes(5) == free + [false, false])
        swipe.switchPane = { _ in }
        #expect(takes(200) == free + [false, true])
        swipe.paneBefore = true
        #expect(takes(5) == free + [false, true])
        #expect(takes(200) == free + [true, true])

        web.loadSimulatedRequest(URLRequest(url: try #require(URL(string: "http://localhost/"))),
                                 responseHTML: "<script>onload = () => setTimeout(() => history.pushState(1, ''))</script>")
        #expect(await eventually { web.backForwardList.backItem != nil })
        #expect(takes(5) == held + [true, true])
        #expect(takes(200) == free + [true, true])
        swipe.paneBefore = false
        #expect(takes(200) == held + [true, true])
        swipe.switchPane = nil
        #expect(takes(200) == held + [true, false])
        swipe.web = nil
        #expect(takes(200) == free + [false, false])
    }

    // a glide that ran out short of half a row eased back against its own direction
    @Test(arguments: [(52.0, -16.0), (52.0, 16.0), (-300.0, 9.0), (2500.0, -0.5), (-2500.0, 0.0)])
    func aLandingGlideOnlyMovesAheadAndRestsOnAWholeRow(velocity: Double, carry: Double) throws {
        let height: CGFloat = 17
        var momentum = try #require(ScrollMomentum(velocity: velocity, rowHeight: height, route: .local, cell: .init(x: 0, y: 0),
                                                   carry: carry, lands: true))
        var place = CGFloat(carry)
        var passed = 0
        var ticks = 0
        while let rows = momentum.advance(1.0 / 120, rowHeight: height), ticks < 1200 {
            passed += rows
            let next = CGFloat(passed) * height + momentum.carry
            #expect((next - place) * velocity >= 0)
            place = next
            ticks += 1
        }
        #expect(ticks < 1200)
        #expect(momentum.carry == 0)
    }
}

private final class FixedPan: UIPanGestureRecognizer {
    var moved = CGPoint.zero
    var speed = CGPoint(x: 0, y: 2000)
    override func translation(in view: UIView?) -> CGPoint { moved }
    override func velocity(in view: UIView?) -> CGPoint { speed }
    override func setTranslation(_ translation: CGPoint, in view: UIView?) { speed = .zero }
}

private final class FixedTouch: UITouch {
    private let place: CGPoint
    override var view: UIView? { hitView }
    private weak var hitView: UIView?

    init(x: CGFloat, hitView: UIView? = nil) {
        place = CGPoint(x: x, y: 200)
        self.hitView = hitView
        super.init()
    }

    override func location(in view: UIView?) -> CGPoint { place }
}

private final class TouchEvent: UIEvent {
    let contacts: Set<UITouch>

    init(_ contacts: Set<UITouch>) {
        self.contacts = contacts
        super.init()
    }

    override var allTouches: Set<UITouch>? { contacts }
}

private final class Phrase: UIDictationPhrase {
    private let said: String
    init(_ said: String) { self.said = said }
    override var text: String { said }
}
