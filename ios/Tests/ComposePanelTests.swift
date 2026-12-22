import agtermCore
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

    @Test func aSentDraftIsNeverKeptForASecondSend() {
        var drafts = ComposeDrafts()
        var draft = ComposeDraft(pane: UUID(), text: "ls")
        drafts.keep(draft, session: UUID())
        #expect(drafts.text(for: draft.pane) == "ls")

        draft.sent = true
        drafts.keep(draft, session: UUID())
        #expect(drafts.text(for: draft.pane) == nil)
    }

    @Test func onlyTextOfAnEndedSideOfThisSessionIsStranded() {
        let session = UUID(), left = UUID(), right = UUID()
        func pane(_ id: UUID, held: Bool? = nil) -> CatalogPane {
            CatalogPane(identity: id, daemon: "d", endpoint: ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx"), held: held)
        }
        var drafts = ComposeDrafts()
        drafts.keep(ComposeDraft(pane: right, text: "make"), session: session)

        #expect(drafts.stranded(session: session, shown: left, panes: [pane(left), pane(right)]) == nil)
        #expect(drafts.stranded(session: session, shown: left, panes: [pane(left)]) == right)
        #expect(drafts.stranded(session: session, shown: left, panes: [pane(left), pane(right, held: true)]) == right)
        #expect(drafts.stranded(session: session, shown: right, panes: [pane(right, held: true)]) == nil)
        #expect(drafts.stranded(session: UUID(), shown: left, panes: [pane(left)]) == nil)
    }
}
