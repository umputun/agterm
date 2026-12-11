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
}
