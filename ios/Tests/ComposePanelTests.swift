import Foundation
import Testing
@testable import agterm

struct ComposePanelTests {
    @Test func aDraftGoesOnlyIntoTheOpenPaneItWasWrittenFor() {
        let pane = UUID()
        let draft = ComposeDraft(pane: pane, text: "hello")

        #expect(draft.blocker(shown: pane, open: true) == nil)
        #expect(draft.blocker(shown: pane, open: false) == ComposeDraft.paused)
        #expect(draft.blocker(shown: UUID(), open: true) == "Written for another pane.")
    }

    @Test func aCardSetsAsideAnUnsentDraftButNeverOneAlreadySent() {
        let pane = UUID()
        var slot = ComposeSlot()
        slot.start(pane: pane)
        slot.open?.text = "ls"
        slot.yield()
        slot.start(pane: pane)
        #expect(slot.open?.text == "ls")

        slot.open?.sent = true
        slot.yield()
        slot.start(pane: pane)
        #expect(slot.open?.text == "")
    }
}
