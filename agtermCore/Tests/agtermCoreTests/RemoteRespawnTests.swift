import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RemoteRespawnTests {
    private let pane = UUID()
    private let session = UUID()
    private func mark(_ generation: Int, epoch: String = "e1") -> RemoteRespawnBook.Mark {
        RemoteRespawnBook.Mark(epoch: epoch, generation: generation)
    }

    private func observe(_ book: RemoteRespawnBook, _ generation: Int, epoch: String = "e1", seed: Bool = false,
                         pane: UUID? = nil) -> Bool {
        book.observe(mark(generation, epoch: epoch), pane: pane ?? self.pane, session: session, seed: seed)
    }

    private func held(_ book: RemoteRespawnBook, pane: UUID? = nil) -> Bool {
        book.held(pane: pane ?? self.pane, session: session)
    }

    @Test func aReconnectSnapshotRecoversAMissedRespawnFrame() {
        let book = RemoteRespawnBook()
        _ = observe(book, 2, seed: true)
        #expect(!held(book))
        #expect(observe(book, 3, seed: true), "a later snapshot is compared, never taken as a new baseline")
    }

    @Test func anOriginRestartIsNeverReadAsOlder() {
        let book = RemoteRespawnBook()
        _ = observe(book, 5, epoch: "old", seed: true)
        _ = held(book)
        #expect(!observe(book, 0, epoch: "new", seed: true))
        #expect(observe(book, 1, epoch: "new"))
    }

    @Test func aGenerationIsConsumedOnlyByAnAcknowledgedAttachAndFailuresAreBounded() {
        let book = RemoteRespawnBook()
        _ = observe(book, 0, seed: true)
        _ = observe(book, 1)
        #expect(held(book))

        for _ in 1..<RemoteRespawnBook.maxAttempts {
            book.attachStarted(pane: pane, session: session)
            #expect(held(book), "an attach that exits before reporting retries the same generation")
        }
        book.attachStarted(pane: pane, session: session)
        #expect(!held(book), "the attempts for one generation are bounded")
        #expect(observe(book, 2), "a newer respawn starts a fresh budget")
        book.attachStarted(pane: pane, session: session)
        book.acknowledged(pane: pane)
        #expect(!held(book))
    }

    // the acknowledgement once consumed the newest mark, skipping a respawn that arrived during the attach
    @Test func anAcknowledgementConsumesOnlyTheGenerationItsAttachStartedFor() {
        let book = RemoteRespawnBook()
        _ = observe(book, 0, seed: true)
        _ = observe(book, 1)
        _ = held(book)
        book.attachStarted(pane: pane, session: session)
        #expect(!observe(book, 2), "an attach in flight is not started twice")
        book.acknowledged(pane: pane)
        #expect(held(book), "respawn 2 is still owed after the attach for 1 reported")
    }
}
