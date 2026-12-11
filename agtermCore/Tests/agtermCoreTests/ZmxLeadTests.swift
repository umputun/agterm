import Foundation
import Testing
@testable import agtermCore

struct ZmxLeadTests {
    @Test func aDropReclaimsFromALeadingAttachOrTheOneAnUnreportedReconnectWasReclaiming() throws {
        var leading = ZmxLeadState(attachment: ZmxLeadAttachment(nonce: "n1", claim: false))
        #expect(leading.reclaimAfterDrop == nil)
        _ = leading.apply(try #require(ZmxLeadNotice(title: "zmx-role;n1:leader:2")))
        #expect(leading.reclaimAfterDrop == "n1")

        let claiming = ZmxLeadState(attachment: ZmxLeadAttachment(nonce: "n3", claim: true))
        #expect(claiming.reclaimAfterDrop == "n3")

        var following = ZmxLeadState(attachment: ZmxLeadAttachment(nonce: "n2", claim: false, reclaim: "n1"))
        #expect(following.reclaimAfterDrop == "n1")
        _ = following.apply(try #require(ZmxLeadNotice(title: "zmx-role;n2:follower:3")))
        #expect(following.reclaimAfterDrop == nil)
    }

    @Test func stateDropsAnotherAttachmentsReportAndAnOlderGeneration() throws {
        var state = ZmxLeadState(attachment: ZmxLeadAttachment(nonce: "n1", claim: true))
        #expect(state.apply(try #require(ZmxLeadNotice(title: "zmx-role;n1:leader:5"))))

        #expect(!state.apply(try #require(ZmxLeadNotice(title: "zmx-role;forged:follower:9"))))
        #expect(!state.apply(try #require(ZmxLeadNotice(title: "zmx-role;n1:follower:4"))))
        #expect(!state.apply(try #require(ZmxLeadNotice(title: "zmx-role;n1:leader:6"))))
        #expect(state.role == .leader)
    }

    @MainActor
    @Test func anArmedLeadWaitsForThePanesNextAttachAndIsSavedUntilThen() throws {
        let book = ZmxLeadBook()
        let pane = UUID(), gone = UUID(), unused = UUID()
        book.arm([pane: "n1", gone: "n2", unused: "n3"])

        #expect(book.pendingReclaim(pane: pane) == "n1")
        #expect(book.savedLead(pane: pane) == "n1")

        let attach = ZmxLeadAttachment(nonce: "n4", claim: false, reclaim: "n1")
        book.begin(attach, pane: pane)
        book.forget(pane: gone)
        book.disarm([unused])

        #expect(book.pendingReclaim(pane: pane) == nil)
        #expect(book.savedLead(pane: pane) == "n1")
        _ = book.apply(try #require(ZmxLeadNotice(title: "zmx-role;n4:follower:1")), pane: pane)
        book.arm([pane: "n1"])
        #expect(book.savedLead(pane: pane) == nil)
        #expect(book.savedLead(pane: gone) == nil)
        #expect(book.savedLead(pane: unused) == nil)
    }
}
