import Foundation
import Testing
@testable import agterm

struct ComposeSheetTests {
    @Test func aDraftGoesOnlyIntoTheOpenPaneItWasWrittenFor() {
        let pane = UUID()
        let draft = ComposeDraft(pane: pane, text: "hello")

        #expect(draft.blocker(shown: pane, open: true) == nil)
        #expect(draft.blocker(shown: pane, open: false) == ComposeDraft.paused)
        #expect(draft.blocker(shown: UUID(), open: true) == "Written for another pane.")
    }

    @Test(arguments: [(PasteOutcome.sent, nil), (.closed, ComposeDraft.paused), (.refused, PasteOutcome.refusal)])
    func eachUnsentPasteOutcomeHasItsReason(outcome: PasteOutcome, reason: String?) {
        #expect(ComposeDraft.refusal(outcome) == reason)
    }

    @Test func anAskSetsTheDraftAsideForItsPaneUntilComposeOpensThere() {
        let pane = UUID()
        var slot = ComposeSlot()
        slot.start(pane: pane)
        slot.open?.text = "draft"

        slot.yield()
        #expect(slot.open == nil)
        slot.start(pane: pane)

        #expect(slot.open?.text == "draft")
        #expect(slot.setAside.isEmpty)
    }

    @Test func composeOnAnotherPaneStartsEmptyAndLeavesTheSetAsideDraft() {
        let left = UUID()
        var slot = ComposeSlot()
        slot.start(pane: left)
        slot.open?.text = "draft"
        slot.yield()

        slot.start(pane: UUID())
        #expect(slot.open?.text == "")
        slot.open = nil
        slot.start(pane: left)

        #expect(slot.open?.text == "draft")
    }

    @Test func onlyATextSetAsideForThePaneCanBeRecovered() {
        let pane = UUID(), other = UUID()
        var slot = ComposeSlot()
        #expect(slot.saved(for: pane) == nil)

        slot.start(pane: pane)
        slot.yield()
        #expect(slot.saved(for: pane) == nil)

        slot.start(pane: pane)
        slot.open?.text = "draft"
        slot.yield()
        #expect(slot.saved(for: pane)?.text == "draft")
        #expect(slot.saved(for: other) == nil)

        slot.start(pane: pane)
        #expect(slot.saved(for: pane) == nil)
    }
}
