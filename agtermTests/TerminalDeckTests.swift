import AppKit
import SwiftUI
import XCTest
@testable import agterm

@MainActor
final class TerminalDeckTests: XCTestCase {
    func testHiddenHostsAreMeasuredOnlyAtTheDeckSize() {
        let recorder = DeckRecorder()
        let host = NSHostingView(rootView: DeckFixture(recorder: recorder, selected: 0))
        host.frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize

        XCTAssertEqual(recorder.views.count, 96)
        XCTAssertEqual(Set(recorder.proposals.keys), Set(0..<96))
        XCTAssertTrue(recorder.proposals.values.allSatisfy { proposals in
            !proposals.isEmpty && proposals.allSatisfy { $0.width == 900 && $0.height == 750 }
        }, "terminal hosts must not receive speculative min/ideal/max size proposals")
        XCTAssertEqual(host.fittingSize, CGSize(width: 640, height: 400))
    }

    // pins the two empty rows above both panes of a split while the title bar is hidden
    func testSplitPanesReachTheWindowTopWithTheTitleBarHidden() throws {
        let recorder = DeckRecorder()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let host = NSHostingView(rootView: TerminalDeck {
            HSplitView {
                DeckPaneInset { DeckProbe(index: 0, recorder: recorder) }
                DeckPaneInset { DeckProbe(index: 1, recorder: recorder) }
            }
        }.ignoresSafeArea(.container, edges: .top))
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(host.safeAreaInsets.top, 0)
        for index in 0...1 {
            let pane = try XCTUnwrap(recorder.views[index])
            XCTAssertEqual(pane.convert(pane.bounds, to: nil).maxY, 400, "pane \(index)")
        }
    }
}

@MainActor
private final class DeckRecorder {
    var views: [Int: NSView] = [:]
    var proposals: [Int: [ProposedViewSize]] = [:]
    var creations = 0
}

private struct DeckFixture: View {
    let recorder: DeckRecorder
    let selected: Int

    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 300)
            VStack(spacing: 0) {
                Color.clear.frame(height: 50)
                TerminalDeck {
                    ForEach(0..<96, id: \.self) { index in
                        ZStack {
                            DeckProbe(index: index, recorder: recorder)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            Color.clear.allowsHitTesting(false)
                        }
                        .opacity(index == selected ? 1 : 0)
                        .allowsHitTesting(index == selected)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, minHeight: 400)
    }
}

private struct DeckProbe: NSViewRepresentable {
    let index: Int
    let recorder: DeckRecorder

    func makeNSView(context _: Context) -> NSView {
        let view = NSView()
        recorder.views[index] = view
        recorder.creations += 1
        return view
    }

    func updateNSView(_ view: NSView, context _: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: NSView, context _: Context) -> CGSize? {
        recorder.proposals[index, default: []].append(proposal)
        return proposal.replacingUnspecifiedDimensions(by: CGSize(width: 800, height: 600))
    }
}
